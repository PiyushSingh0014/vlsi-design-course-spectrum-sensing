`timescale 1 ns / 1 ps

module vector_accumulator#(
    parameter DATA_W  = 16,
    parameter ACCUM_W = 16  // Max per lag is 12 * 1024 = 12,288 (fits signed 16-bit)
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,

    input                           valid_in,
    input      [12:0]               bin_idx_in,

    input  signed [DATA_W-1:0]      x_in_L1,
    input  signed [DATA_W-1:0]      y_in_L1,
    input  signed [DATA_W-1:0]      x_in_L2,
    input  signed [DATA_W-1:0]      y_in_L2,
    input  signed [DATA_W-1:0]      x_in_L3,
    input  signed [DATA_W-1:0]      y_in_L3,

    output reg                      valid_out,
    output reg [12:0]               bin_idx_out,
    output reg signed [ACCUM_W-1:0] x_accum_L1,
    output reg signed [ACCUM_W-1:0] y_accum_L1,
    output reg signed [ACCUM_W-1:0] x_accum_L2,
    output reg signed [ACCUM_W-1:0] y_accum_L2,
    output reg signed [ACCUM_W-1:0] x_accum_L3,
    output reg signed [ACCUM_W-1:0] y_accum_L3
);

    (* ram_style = "block" *) reg signed [ACCUM_W-1:0] ram_x_L1 [0:8191];
    (* ram_style = "block" *) reg signed [ACCUM_W-1:0] ram_y_L1 [0:8191];
    (* ram_style = "block" *) reg signed [ACCUM_W-1:0] ram_x_L2 [0:8191];
    (* ram_style = "block" *) reg signed [ACCUM_W-1:0] ram_y_L2 [0:8191];
    (* ram_style = "block" *) reg signed [ACCUM_W-1:0] ram_x_L3 [0:8191];
    (* ram_style = "block" *) reg signed [ACCUM_W-1:0] ram_y_L3 [0:8191];

    integer i;
    initial begin
        for (i = 0; i < 8192; i = i + 1) begin
            ram_x_L1[i] = 0; ram_y_L1[i] = 0;
            ram_x_L2[i] = 0; ram_y_L2[i] = 0;
            ram_x_L3[i] = 0; ram_y_L3[i] = 0;
        end
    end

    reg [31:0] global_valid_cnt = 0;

    reg        valid_d1;
    reg [12:0] bin_d1;
    reg [31:0] global_cnt_d1;

    reg signed [DATA_W-1:0]  x1_d1, y1_d1, x2_d1, y2_d1, x3_d1, y3_d1;
    reg signed [ACCUM_W-1:0] prev_x1, prev_y1, prev_x2, prev_y2, prev_x3, prev_y3;

    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            global_valid_cnt <= 32'd0;
            valid_d1         <= 1'b0;
            bin_d1           <= 13'd0;
            global_cnt_d1    <= 32'd0;
        end else if (sys_en) begin
            if (valid_in && global_valid_cnt < 32'd106496)
                global_valid_cnt <= global_valid_cnt + 32'd1;

            valid_d1      <= valid_in;
            bin_d1        <= bin_idx_in;
            global_cnt_d1 <= global_valid_cnt;
        end
    end

    // Separate BRAM read/write block (no async reset so Vivado infers True BRAM)
    always @(posedge sys_clk) begin
        if (sys_en) begin
            // STAGE 1: Parallel BRAM Read
            x1_d1 <= x_in_L1; y1_d1 <= y_in_L1;
            x2_d1 <= x_in_L2; y2_d1 <= y_in_L2;
            x3_d1 <= x_in_L3; y3_d1 <= y_in_L3;

            prev_x1 <= ram_x_L1[bin_idx_in]; prev_y1 <= ram_y_L1[bin_idx_in];
            prev_x2 <= ram_x_L2[bin_idx_in]; prev_y2 <= ram_y_L2[bin_idx_in];
            prev_x3 <= ram_x_L3[bin_idx_in]; prev_y3 <= ram_y_L3[bin_idx_in];

            // STAGE 2: Independent Per-Lag Accumulation (Frames 0..12 only)
            if (valid_d1 && (global_cnt_d1 < 32'd106496)) begin
                if (global_cnt_d1 < 32'd8192) begin
                    // Frame 0: Delay lines empty -> initialize
                    ram_x_L1[bin_d1] <= 0; ram_y_L1[bin_d1] <= 0;
                    ram_x_L2[bin_d1] <= 0; ram_y_L2[bin_d1] <= 0;
                    ram_x_L3[bin_d1] <= 0; ram_y_L3[bin_d1] <= 0;
                end else if (global_cnt_d1 < 32'd16384) begin
                    // Frame 1: Only Lag 1 valid (1st of 12)
                    ram_x_L1[bin_d1] <= prev_x1 + x1_d1;
                    ram_y_L1[bin_d1] <= prev_y1 + y1_d1;
                end else if (global_cnt_d1 < 32'd24576) begin
                    // Frame 2: Lags 1 & 2 valid
                    ram_x_L1[bin_d1] <= prev_x1 + x1_d1;
                    ram_y_L1[bin_d1] <= prev_y1 + y1_d1;
                    ram_x_L2[bin_d1] <= prev_x2 + x2_d1;
                    ram_y_L2[bin_d1] <= prev_y2 + y2_d1;
                end else begin
                    // Frames 3..12: All 3 lags valid (ends at 12 + 11 + 10 = 33 vectors)
                    ram_x_L1[bin_d1] <= prev_x1 + x1_d1;
                    ram_y_L1[bin_d1] <= prev_y1 + y1_d1;
                    ram_x_L2[bin_d1] <= prev_x2 + x2_d1;
                    ram_y_L2[bin_d1] <= prev_y2 + y2_d1;
                    ram_x_L3[bin_d1] <= prev_x3 + x3_d1;
                    ram_y_L3[bin_d1] <= prev_y3 + y3_d1;
                end
            end
        end
    end

    // STAGE 3: Single Clean Dump on Frame 12 (98304 .. 106495)
    wire dump_window = valid_d1 && (global_cnt_d1 >= 32'd98304) && (global_cnt_d1 < 32'd106496);

    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            valid_out  <= 1'b0;
            bin_idx_out <= 13'd0;
            x_accum_L1 <= 0; y_accum_L1 <= 0;
            x_accum_L2 <= 0; y_accum_L2 <= 0;
            x_accum_L3 <= 0; y_accum_L3 <= 0;
        end else if (sys_en) begin
            valid_out   <= dump_window;
            bin_idx_out <= bin_d1;
            if (dump_window) begin
                x_accum_L1 <= prev_x1 + x1_d1;
                y_accum_L1 <= prev_y1 + y1_d1;
                x_accum_L2 <= prev_x2 + x2_d1;
                y_accum_L2 <= prev_y2 + y2_d1;
                x_accum_L3 <= prev_x3 + x3_d1;
                y_accum_L3 <= prev_y3 + y3_d1;
            end else begin
                x_accum_L1 <= 0; y_accum_L1 <= 0;
                x_accum_L2 <= 0; y_accum_L2 <= 0;
                x_accum_L3 <= 0; y_accum_L3 <= 0;
            end
        end
    end

endmodule