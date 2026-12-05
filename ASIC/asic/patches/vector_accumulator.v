`timescale 1 ns / 1 ps
// -----------------------------------------------------------------------------
// ARCHITECTURAL NOVELTY 1b -- Multi-Lag Coherent Accumulation (HE-MCWSS Step 3)
//
//     x_l,k = sum over r in [P_active - l] of x_l,r,k        (per lag)
//     phi_k = arctan2( y_1,k , x_1,k )                       (LAG-1 TAP)
//
// This module keeps the THREE PER-LAG accumulations separate rather than
// collapsing them into one resultant.  Two reasons:
//
//  1. THE LAG-1 TAP.  Step 3 takes the detection magnitude from the multi-lag
//     data but the ANGLE from the lag-1 sum only -- the dashed "Lag-1 Tap
//     x1, y1" line in the HE-MCWSS block diagram.  A lag-l phase difference
//     advances l times as fast as a lag-1 one, so only the lag-1 resultant
//     carries an unambiguous phi_k -> f_k mapping.  The original RTL summed all
//     three lags and took the angle off the total, giving up to 85 deg of error.
//
//  2. THE COHERENT SUM HAS BLIND SPOTS.  Under H1 the three lag groups sit at
//     theta, 2*theta and 3*theta, so
//         |N1*e^(j.theta) + N2*e^(j2.theta) + N3*e^(j3.theta)|
//     equals 33 only near theta = 0.  Swept across the band it ranges 1.7..33
//     and lands BELOW the H0 mean over 16.5% of the spectrum.  Keeping the lags
//     separate lets cwss_node_top choose the combining rule -- see LAG_COMBINE
//     there.  Both rules are available; only the accumulation is done here.
//
// OTHER FIXES vs. original
//  * Hard-coded sample counts (global_cnt < 8192/16384/24576, dump at >= 90112)
//    baked in P_m = 13 and broke under Dynamic Coset Scaling.  Lag membership
//    now comes from lag_valid.
//  * The RAMs were never cleared, so a second sensing period accumulated on top
//    of the first.  Entries are zeroed as they are read out.
//  * valid_out asserted for every sample from 90112 onward, emitting two
//    different partial sums per bin.  It is now one pulse per bin per period.
// -----------------------------------------------------------------------------
module vector_accumulator#(
    parameter DATA_W  = 16,
    parameter ACCUM_W = 20,
    parameter NM_LOG2 = 13,
    parameter LMAX    = 3
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,

    // ---- ACQUIRE ---------------------------------------------------------
    input                           acc_valid,
    input      [NM_LOG2-1:0]        acc_bin,
    input      [LMAX-1:0]           lag_valid,
    input  signed [DATA_W-1:0]      x_in_L1,
    input  signed [DATA_W-1:0]      y_in_L1,
    input  signed [DATA_W-1:0]      x_in_L2,
    input  signed [DATA_W-1:0]      y_in_L2,
    input  signed [DATA_W-1:0]      x_in_L3,
    input  signed [DATA_W-1:0]      y_in_L3,

    // ---- READOUT ---------------------------------------------------------
    input                           ro_valid,
    input      [NM_LOG2-1:0]        ro_addr,

    output reg                      valid_out,
    output reg [NM_LOG2-1:0]        bin_idx_out,
    output reg signed [ACCUM_W-1:0] x_L1_out,      // lag 1 -> phi_k AND |.|
    output reg signed [ACCUM_W-1:0] y_L1_out,
    output reg signed [ACCUM_W-1:0] x_L2_out,
    output reg signed [ACCUM_W-1:0] y_L2_out,
    output reg signed [ACCUM_W-1:0] x_L3_out,
    output reg signed [ACCUM_W-1:0] y_L3_out
);
    localparam DEPTH = (1 << NM_LOG2);
    localparam signed [ACCUM_W-1:0] ZERO_A = 0;

    // =========================================================================
    //  ASIC PORT.  The six inferred block RAMs become six sram_1r1w instances.
    //
    //  The `initial` loop that used to zero them is GONE, and its absence is
    //  the whole reason this module needed touching.  On Xilinx that loop was
    //  the BRAM INIT string in the bitstream; this module accumulates
    //      ram[a] <= ram[a] + contribution
    //  so starting from an undefined array makes the entire sensing period
    //  undefined.  A compiled SRAM has no INIT, so sram_1r1w walks every
    //  address once after reset and writes zero (SELF_CLR = 1).  Hold `start`
    //  off for DEPTH+ cycles after reset -- cwss_m2_asic_top does this.
    //
    //  Read and write behaviour is unchanged: synchronous read gated by sys_en
    //  (OUT_REG = 0, one clock, exactly like `rd_x1 <= ram_x1[rd_addr]`), and
    //  read-OLD on a same-address collision, which is what the FPGA build was
    //  verified with.  Read is at rd_addr, write is at addr_d1 = rd_addr
    //  delayed one clock, so the two never collide anyway.
    // =========================================================================
    wire signed [ACCUM_W-1:0] rd_x1, rd_y1, rd_x2, rd_y2, rd_x3, rd_y3;

    function signed [ACCUM_W-1:0] sx;
        input signed [DATA_W-1:0] v;
        begin sx = {{(ACCUM_W-DATA_W){v[DATA_W-1]}}, v}; end
    endfunction

    wire [NM_LOG2-1:0] rd_addr = acc_valid ? acc_bin : ro_addr;

    reg [NM_LOG2-1:0]        addr_d1;
    reg                      acc_v_d1, ro_v_d1;
    reg [LMAX-1:0]           lag_d1;
    reg signed [DATA_W-1:0]  x1_d1, y1_d1, x2_d1, y2_d1, x3_d1, y3_d1;

    // ASIC: the six reads now come out of the sram_1r1w instances below; only
    // the address/valid/data pipeline stays here.  REV 17c's `initial POWER_UP`
    // on acc_v_d1 / ro_v_d1 / lag_d1 is replaced by a real reset -- an ASIC
    // flop powers up X and stays X until something resets it, and these three
    // are the write enables for all six arrays.
    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            addr_d1  <= {NM_LOG2{1'b0}};
            acc_v_d1 <= 1'b0;
            ro_v_d1  <= 1'b0;
            lag_d1   <= {LMAX{1'b0}};
            x1_d1 <= 0; y1_d1 <= 0;
            x2_d1 <= 0; y2_d1 <= 0;
            x3_d1 <= 0; y3_d1 <= 0;
        end else if (sys_en) begin
            addr_d1  <= rd_addr;
            acc_v_d1 <= acc_valid;
            ro_v_d1  <= ro_valid;
            lag_d1   <= lag_valid;
            x1_d1 <= x_in_L1; y1_d1 <= y_in_L1;
            x2_d1 <= x_in_L2; y2_d1 <= y_in_L2;
            x3_d1 <= x_in_L3; y3_d1 <= y_in_L3;
        end
    end

    // ---- per-lag contribution, gated by r in [P_active - l] -------------
    wire signed [ACCUM_W-1:0] cx1 = lag_d1[0] ? sx(x1_d1) : ZERO_A;
    wire signed [ACCUM_W-1:0] cy1 = lag_d1[0] ? sx(y1_d1) : ZERO_A;
    wire signed [ACCUM_W-1:0] cx2 = lag_d1[1] ? sx(x2_d1) : ZERO_A;
    wire signed [ACCUM_W-1:0] cy2 = lag_d1[1] ? sx(y2_d1) : ZERO_A;
    wire signed [ACCUM_W-1:0] cx3 = lag_d1[2] ? sx(x3_d1) : ZERO_A;
    wire signed [ACCUM_W-1:0] cy3 = lag_d1[2] ? sx(y3_d1) : ZERO_A;

    // ---- one write port serves both "accumulate" and "clear as we read out"
    //      Identical arithmetic to the FPGA build; only the storage changed.
    wire mem_we = sys_en & (acc_v_d1 | ro_v_d1);

    wire signed [ACCUM_W-1:0] wd_x1 = acc_v_d1 ? ($signed(rd_x1) + $signed(cx1)) : ZERO_A;
    wire signed [ACCUM_W-1:0] wd_y1 = acc_v_d1 ? ($signed(rd_y1) + $signed(cy1)) : ZERO_A;
    wire signed [ACCUM_W-1:0] wd_x2 = acc_v_d1 ? ($signed(rd_x2) + $signed(cx2)) : ZERO_A;
    wire signed [ACCUM_W-1:0] wd_y2 = acc_v_d1 ? ($signed(rd_y2) + $signed(cy2)) : ZERO_A;
    wire signed [ACCUM_W-1:0] wd_x3 = acc_v_d1 ? ($signed(rd_x3) + $signed(cx3)) : ZERO_A;
    wire signed [ACCUM_W-1:0] wd_y3 = acc_v_d1 ? ($signed(rd_y3) + $signed(cy3)) : ZERO_A;

    // clr_busy is intentionally left open: every array here is DEPTH deep and
    // they all finish together, so cwss_m2_asic_top simply waits DEPTH+ cycles
    // rather than plumbing six busy flags up through cwss_node_top.
    sram_1r1w #(.WIDTH(ACCUM_W), .DEPTH(DEPTH), .AW(NM_LOG2),
                .OUT_REG(0), .SELF_CLR(1))
    u_ram_x1 (.clk(sys_clk), .rst_n(sys_nrst), .we(mem_we), .waddr(addr_d1),
              .wdata(wd_x1), .re(sys_en), .raddr(rd_addr), .rdata(rd_x1),
              .oreg_en(1'b1), .clr_busy());

    sram_1r1w #(.WIDTH(ACCUM_W), .DEPTH(DEPTH), .AW(NM_LOG2),
                .OUT_REG(0), .SELF_CLR(1))
    u_ram_y1 (.clk(sys_clk), .rst_n(sys_nrst), .we(mem_we), .waddr(addr_d1),
              .wdata(wd_y1), .re(sys_en), .raddr(rd_addr), .rdata(rd_y1),
              .oreg_en(1'b1), .clr_busy());

    sram_1r1w #(.WIDTH(ACCUM_W), .DEPTH(DEPTH), .AW(NM_LOG2),
                .OUT_REG(0), .SELF_CLR(1))
    u_ram_x2 (.clk(sys_clk), .rst_n(sys_nrst), .we(mem_we), .waddr(addr_d1),
              .wdata(wd_x2), .re(sys_en), .raddr(rd_addr), .rdata(rd_x2),
              .oreg_en(1'b1), .clr_busy());

    sram_1r1w #(.WIDTH(ACCUM_W), .DEPTH(DEPTH), .AW(NM_LOG2),
                .OUT_REG(0), .SELF_CLR(1))
    u_ram_y2 (.clk(sys_clk), .rst_n(sys_nrst), .we(mem_we), .waddr(addr_d1),
              .wdata(wd_y2), .re(sys_en), .raddr(rd_addr), .rdata(rd_y2),
              .oreg_en(1'b1), .clr_busy());

    sram_1r1w #(.WIDTH(ACCUM_W), .DEPTH(DEPTH), .AW(NM_LOG2),
                .OUT_REG(0), .SELF_CLR(1))
    u_ram_x3 (.clk(sys_clk), .rst_n(sys_nrst), .we(mem_we), .waddr(addr_d1),
              .wdata(wd_x3), .re(sys_en), .raddr(rd_addr), .rdata(rd_x3),
              .oreg_en(1'b1), .clr_busy());

    sram_1r1w #(.WIDTH(ACCUM_W), .DEPTH(DEPTH), .AW(NM_LOG2),
                .OUT_REG(0), .SELF_CLR(1))
    u_ram_y3 (.clk(sys_clk), .rst_n(sys_nrst), .we(mem_we), .waddr(addr_d1),
              .wdata(wd_y3), .re(sys_en), .raddr(rd_addr), .rdata(rd_y3),
              .oreg_en(1'b1), .clr_busy());

    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            valid_out <= 1'b0; bin_idx_out <= {NM_LOG2{1'b0}};
            x_L1_out <= 0; y_L1_out <= 0;
            x_L2_out <= 0; y_L2_out <= 0;
            x_L3_out <= 0; y_L3_out <= 0;
        end else if (sys_en) begin
            valid_out   <= ro_v_d1;
            bin_idx_out <= addr_d1;
            x_L1_out <= rd_x1; y_L1_out <= rd_y1;
            x_L2_out <= rd_x2; y_L2_out <= rd_y2;
            x_L3_out <= rd_x3; y_L3_out <= rd_y3;
        end
    end
endmodule
