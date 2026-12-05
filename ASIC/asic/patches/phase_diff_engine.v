`timescale 1 ns / 1 ps
// -----------------------------------------------------------------------------
// ARCHITECTURAL NOVELTY 1a -- Multi-Lag Phase Expansion.
//
// HE-MCWSS Step 2:
//     for l in [L_max], for r in [P_active - l], for k in [N_m]:
//         R = Y_k^(r+l) / Y_k^(r)
// Realised as a phase subtraction: arg(R) = phi_k^(r+l) - phi_k^(r).  Three
// BRAM lag lines form a 3-deep per-bin shift register, so lags 1, 2 and 3 all
// come out in parallel at one bin per clock (0 DSP, 3 BRAMs).
//
// FIX vs. original: the original produced all three differences unconditionally
// from the very first coset.  At coset r the lag-l lag line still holds the
// RESET VALUE (or last period's data) whenever r < l, so lag-2 and lag-3 were
// injecting garbage vectors into the coherent sum for the first cosets of every
// period.  lag_valid_out now gates each lag on, exactly reproducing the
// algorithm's r in [P_active - l] bound: lag l contributes only from coset l
// onwards, giving 12 + 11 + 10 = 33 vectors for P_active = 13.
// -----------------------------------------------------------------------------
module phase_diff_engine#(
    parameter PHASE_RES = 16,
    parameter NM_LOG2   = 13,
    parameter LMAX      = 3
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,

    input                           acq_valid,
    input      [NM_LOG2-1:0]        acq_bin,
    input      [3:0]                acq_coset,
    input      [PHASE_RES-1:0]      phase_in,

    output reg                      valid_out,
    output reg [NM_LOG2-1:0]        bin_idx_out,
    output reg [LMAX-1:0]           lag_valid_out,
    output reg [PHASE_RES-1:0]      phase_diff_L1,
    output reg [PHASE_RES-1:0]      phase_diff_L2,
    output reg [PHASE_RES-1:0]      phase_diff_L3
);
    localparam DEPTH = (1 << NM_LOG2);

    // =========================================================================
    //  ASIC PORT.  Three inferred block RAMs -> three sram_1r1w instances.
    //
    //  These are the multi-lag phase history: bin k's phase from one, two and
    //  three cosets ago.  The `initial` zeroing is gone (it was a bitstream
    //  INIT string, which silicon does not have), so sram_1r1w clears itself
    //  after reset instead.  Until it finishes, its read data is forced to
    //  zero, which is exactly what prev_L1..L3 used to be reset to -- so the
    //  cascade behaves identically without those three registers existing.
    //
    //  prev_L1..L3 were registers written only when acq_valid.  sram_1r1w's
    //  read register has the same enable (re = sys_en & acq_valid) and the
    //  same hold-when-disabled behaviour, so they become wires with no change
    //  in timing or in the number of pipeline stages.
    // =========================================================================
    wire [PHASE_RES-1:0] prev_L1, prev_L2, prev_L3;

    reg [PHASE_RES-1:0] phase_d1;
    reg                 valid_d1;
    reg [NM_LOG2-1:0]   bin_d1;
    reg [LMAX-1:0]      lag_v_d1;

    //  Declared AFTER valid_d1, deliberately.  Verilog wants declaration
    //  before use, and Xcelium enforces it strictly in procedural contexts
    //  while quietly tolerating it in a continuous assignment -- so an
    //  ordering mistake here compiles today and fails on the next tool.
    wire mem_re = sys_en & acq_valid;
    wire mem_we = sys_en & valid_d1;

    // lag l is only defined once l cosets have already been seen
    wire [LMAX-1:0] lag_valid_now = { (acq_coset >= 4'd3),
                                      (acq_coset >= 4'd2),
                                      (acq_coset >= 4'd1) };

    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            phase_d1 <= 0; valid_d1 <= 0; bin_d1 <= 0; lag_v_d1 <= 0;
        end else if (sys_en) begin
            // the three lag taps are read in parallel by the RAMs below
            valid_d1 <= acq_valid;
            phase_d1 <= phase_in;
            bin_d1   <= acq_bin;
            lag_v_d1 <= lag_valid_now;
        end
    end

    // ---- cascade shift : t -> L1, L1 -> L2, L2 -> L3 ---------------------
    //      Same arithmetic, same addresses, same enables.  Only the storage
    //      changed.  Read at acq_bin, write at bin_d1 = acq_bin one clock
    //      later, so the ports never collide on the same address.
    sram_1r1w #(.WIDTH(PHASE_RES), .DEPTH(DEPTH), .AW(NM_LOG2),
                .OUT_REG(0), .SELF_CLR(1))
    u_ram_L1 (.clk(sys_clk), .rst_n(sys_nrst), .we(mem_we), .waddr(bin_d1),
              .wdata(phase_d1), .re(mem_re), .raddr(acq_bin), .rdata(prev_L1),
              .oreg_en(1'b1), .clr_busy());

    sram_1r1w #(.WIDTH(PHASE_RES), .DEPTH(DEPTH), .AW(NM_LOG2),
                .OUT_REG(0), .SELF_CLR(1))
    u_ram_L2 (.clk(sys_clk), .rst_n(sys_nrst), .we(mem_we), .waddr(bin_d1),
              .wdata(prev_L1), .re(mem_re), .raddr(acq_bin), .rdata(prev_L2),
              .oreg_en(1'b1), .clr_busy());

    sram_1r1w #(.WIDTH(PHASE_RES), .DEPTH(DEPTH), .AW(NM_LOG2),
                .OUT_REG(0), .SELF_CLR(1))
    u_ram_L3 (.clk(sys_clk), .rst_n(sys_nrst), .we(mem_we), .waddr(bin_d1),
              .wdata(prev_L2), .re(mem_re), .raddr(acq_bin), .rdata(prev_L3),
              .oreg_en(1'b1), .clr_busy());

    // ---- modular phase difference (natural 2's-complement wrap) ----------
    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            valid_out <= 0; bin_idx_out <= 0; lag_valid_out <= 0;
            phase_diff_L1 <= 0; phase_diff_L2 <= 0; phase_diff_L3 <= 0;
        end else if (sys_en) begin
            valid_out     <= valid_d1;
            bin_idx_out   <= bin_d1;
            lag_valid_out <= lag_v_d1;
            phase_diff_L1 <= $signed(phase_d1) - $signed(prev_L1);
            phase_diff_L2 <= $signed(phase_d1) - $signed(prev_L2);
            phase_diff_L3 <= $signed(phase_d1) - $signed(prev_L3);
        end
    end
endmodule
