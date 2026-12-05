`timescale 1 ns/ 1 ps

module psd_energy#(
    parameter IN_WIDTH = 8,
    parameter OUT_WIDTH = 24,
    parameter TRUNC_SHIFT = 0 
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,

    input      [IN_WIDTH-1:0]       din_r,
    input      [IN_WIDTH-1:0]       din_i,

    output reg [OUT_WIDTH-1:0]      energy_out
);

    // Cycle 1: Register inputs
    reg signed [IN_WIDTH-1:0] i_reg, q_reg;
    always @(posedge sys_clk) begin
        if (sys_en) begin
            i_reg <= din_r;
            q_reg <= din_i;
        end
    end

    // Cycle 2: Multiplication (I^2 and Q^2)
    reg [IN_WIDTH*2-1:0] i_sq, q_sq;
    always @(posedge sys_clk) begin
        if (sys_en) begin
            i_sq <= $signed(i_reg) * $signed(i_reg);
            q_sq <= $signed(q_reg) * $signed(q_reg);
        end
    end

    // Cycle 3: Accumulation (I^2 + Q^2)
    localparam SUM_W = IN_WIDTH * 2 + 1; // 17 bits
    reg [SUM_W-1:0] sum_sq;
    always @(posedge sys_clk) begin
        if (sys_en) sum_sq <= i_sq + q_sq;
    end

    // Cycle 4: Dynamic Truncation and Saturation
    wire [OUT_WIDTH-1:0] max_val = {OUT_WIDTH{1'b1}};
    
    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            energy_out <= 0;
        end else if (sys_en) begin
            
            // THE FIX: Check if our output container is already big enough!
            if (OUT_WIDTH >= SUM_W) begin
                // No overflow is mathematically possible. Just assign it.
                energy_out <= (sum_sq >> TRUNC_SHIFT);
            end else begin
                // Only run this dangerous replication logic if OUT_WIDTH is smaller
                if (sum_sq >= ( {{(SUM_W - OUT_WIDTH){1'b0}}, max_val} << TRUNC_SHIFT )) begin
                    energy_out <= max_val; 
                end else begin
                    energy_out <= sum_sq[TRUNC_SHIFT +: OUT_WIDTH]; 
                end
            end
            
        end
    end
endmodule