`timescale 1ns / 1ps

module seven_segment_controller(
    input wire clk,             // 100 MHz clock
    input wire [12:0] freq_in,  // True Frequency to display on left 4 digits
    input wire [15:0] psd_in,   // Scaled PSD to display on right 4 digits
    output reg [7:0] anode,     // Active-low Anodes (Selects which digit is on)
    output reg [7:0] seg        // Active-low Segments {DP, G, F, E, D, C, B, A}
);

    // 1. Clock Divider for Multiplexing (~1 kHz refresh rate)
    reg [16:0] refresh_counter = 0;
    always @(posedge clk) begin
        refresh_counter <= refresh_counter + 1;
    end
    wire [2:0] active_digit = refresh_counter[16:14];

    // 2. Binary to BCD Converter (Shift-Add-3 Algorithm)
    // Converts computer binary to human-readable Base 10 (0-9)
    function [15:0] bin2bcd(input [15:0] bin);
        integer i;
        reg [15:0] temp; // ⚠️ FIX: Internal register for bit-slicing
        begin
            temp = 0;
            for (i = 15; i >= 0; i = i - 1) begin
                if (temp[3:0] >= 5)   temp[3:0] = temp[3:0] + 3;
                if (temp[7:4] >= 5)   temp[7:4] = temp[7:4] + 3;
                if (temp[11:8] >= 5)  temp[11:8] = temp[11:8] + 3;
                if (temp[15:12] >= 5) temp[15:12] = temp[15:12] + 3;
                temp = {temp[14:0], bin[i]};
            end
            bin2bcd = temp; // Assign final value back to the function name
        end
    endfunction

    wire [15:0] freq_bcd = bin2bcd({3'b000, freq_in});
    wire [15:0] psd_bcd  = bin2bcd(psd_in);

    // 3. Digit Multiplexer
    reg [3:0] current_bcd_digit;
    always @(*) begin
        case(active_digit)
            // Right 4 digits (PSD Energy)
            3'd0: begin anode = 8'b11111110; current_bcd_digit = psd_bcd[3:0];   end
            3'd1: begin anode = 8'b11111101; current_bcd_digit = psd_bcd[7:4];   end
            3'd2: begin anode = 8'b11111011; current_bcd_digit = psd_bcd[11:8];  end
            3'd3: begin anode = 8'b11110111; current_bcd_digit = psd_bcd[15:12]; end
            // Left 4 digits (Frequency)
            3'd4: begin anode = 8'b11101111; current_bcd_digit = freq_bcd[3:0];   end
            3'd5: begin anode = 8'b11011111; current_bcd_digit = freq_bcd[7:4];   end
            3'd6: begin anode = 8'b10111111; current_bcd_digit = freq_bcd[11:8];  end
            3'd7: begin anode = 8'b01111111; current_bcd_digit = freq_bcd[15:12]; end
            default: begin anode = 8'b11111111; current_bcd_digit = 4'h0; end
        endcase // ⚠️ Note: Changed caseend to endcase for standard Verilog
    end

    // 4. BCD to 7-Segment Decoder (Active-Low for Nexys A7)
    always @(*) begin
        case(current_bcd_digit)
            4'h0: seg = 8'b11000000; // 0
            4'h1: seg = 8'b11111001; // 1
            4'h2: seg = 8'b10100100; // 2
            4'h3: seg = 8'b10110000; // 3
            4'h4: seg = 8'b10011001; // 4
            4'h5: seg = 8'b10010010; // 5
            4'h6: seg = 8'b10000010; // 6
            4'h7: seg = 8'b11111000; // 7
            4'h8: seg = 8'b10000000; // 8
            4'h9: seg = 8'b10010000; // 9
            default: seg = 8'b11111111; // Off
        endcase
    end
endmodule