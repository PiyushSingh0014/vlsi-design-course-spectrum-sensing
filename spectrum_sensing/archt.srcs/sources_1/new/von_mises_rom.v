`timescale 1 ns / 1 ps

module von_mises_rom #(
    parameter [1:0] PFA_SEL = 2'd0 // 0: 0.1, 1: 0.05, 2: 0.01, 3: 0.001
)(
    input             sys_clk,
    input             sys_en,
    input      [7:0]  index,
    output reg [15:0] threshold_out
);
    (* rom_style = "block" *) reg [15:0] rom_data [0:1023];

    initial begin
        $readmemh("von_mises_thresh.hex", rom_data);
    end

    always @(posedge sys_clk) begin
        if (sys_en) begin
            threshold_out <= rom_data[{PFA_SEL, index}];
        end
    end
endmodule