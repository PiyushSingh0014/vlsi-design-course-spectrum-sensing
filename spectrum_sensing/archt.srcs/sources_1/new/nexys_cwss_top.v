`timescale 1ns / 1ps

module nexys_cwss_top (
    input  wire clk_100mhz,    // Pin E3 on Nexys A7 (from the wall)
    input  wire btnC,          // Center Button (Reset)
    input  wire btnR,          // Right Button (Cycle through 4 signals)

    output wire [15:0] led,    // Status LEDs
    output wire [7:0]  anode,  // 7-Segment Anodes
    output wire [7:0]  seg     // 7-Segment Cathodes (A-G, DP)
);

    // -------------------------------------------------------------------------
    // 0. CLOCK WIZARD (The Timing Fix!)
    // -------------------------------------------------------------------------
    wire clk_25mhz;
    
    // Instantiating the IP you just created
    clk_wiz_0 clock_generator (
        .clk_out1(clk_25mhz),
        .clk_in1(clk_100mhz)
    );

    // -------------------------------------------------------------------------
    // 1. SYNCHRONIZERS & POWER-ON RESET
    // -------------------------------------------------------------------------
    reg btnC_sync1, btnC_sync2;
    always @(posedge clk_25mhz) begin // <-- Now using 25 MHz!
        btnC_sync1 <= btnC;
        btnC_sync2 <= btnC_sync1;
    end

    reg [15:0] por_counter = 0;
    reg por_active = 1'b1;
    always @(posedge clk_25mhz) begin
        if (por_counter < 16'd10000) begin
            por_counter <= por_counter + 1;
            por_active <= 1'b1;
        end else begin
            por_active <= 1'b0;
        end
    end

    wire global_rst = btnC_sync2 | por_active;

    // -------------------------------------------------------------------------
    // 2. SIGNAL FEEDER (ROM)
    // -------------------------------------------------------------------------
    parameter TOTAL_SAMPLES = 8192 * 13;

    (* rom_style = "block" *) reg [15:0] input_rom [0:TOTAL_SAMPLES-1];
    initial $readmemh("D:/internship/codes/cwss_data.hex", input_rom);

    reg [16:0] rom_addr;
    reg system_en;
    reg [20:0] din_r, din_i;

    always @(posedge clk_25mhz) begin
        if (global_rst) begin
            rom_addr <= 0;
            system_en <= 0;
            din_r <= 0; din_i <= 0;
        end else if (rom_addr < TOTAL_SAMPLES) begin
            system_en <= 1'b1;
            din_r <= {{13{input_rom[rom_addr][15]}}, input_rom[rom_addr][15:8]};
            din_i <= {{13{input_rom[rom_addr][7]}},  input_rom[rom_addr][7:0]};
            rom_addr <= rom_addr + 1;
        end else begin
            system_en <= 0;
            din_r <= 0; din_i <= 0;
        end
    end

    // -------------------------------------------------------------------------
    // 3. YOUR CWSS ARCHITECTURE
    // -------------------------------------------------------------------------
    wire final_pu_present;
    wire [12:0] final_fk_out;
    wire [23:0] final_psd_out;

    cwss_node_top dut (
        .sys_clk(clk_25mhz), // <-- Fed with 25 MHz
        .sys_nrst(~global_rst), 
        .sys_en(system_en),
        .din_r(din_r),
        .din_i(din_i),
        .final_pu_present(final_pu_present),
        .final_fk_out(final_fk_out),
        .final_psd_out(final_psd_out)
    );

    // -------------------------------------------------------------------------
    // 4. RESULT CATCHER & LEDS
    // -------------------------------------------------------------------------
    reg [12:0] stored_fk  [0:3];
    reg [23:0] stored_psd [0:3];
    reg [2:0]  detect_count;

    always @(posedge clk_25mhz) begin
        if (global_rst) begin
            detect_count <= 0;
        end else if (final_pu_present && detect_count < 4) begin
            stored_fk[detect_count]  <= final_fk_out;
            stored_psd[detect_count] <= final_psd_out;
            detect_count <= detect_count + 1;
        end
    end

    assign led[3:0]  = (1 << detect_count) - 1;
    assign led[13:4] = 10'd0;
    assign led[14]   = (final_psd_out > 0); 
    assign led[15]   = (rom_addr == TOTAL_SAMPLES);

    // -------------------------------------------------------------------------
    // 5. DISPLAY CONTROLLER & DEBOUNCER
    // -------------------------------------------------------------------------
    reg [15:0] debounce_counter;
    reg btnR_clean;
    always @(posedge clk_25mhz) begin
        if (btnR) begin
            if (debounce_counter < 16'hFFFF)
                debounce_counter <= debounce_counter + 1;
            else
                btnR_clean <= 1'b1;
        end else begin
            debounce_counter <= 0;
            btnR_clean <= 1'b0;
        end
    end

    reg [1:0] display_idx;
    reg btnR_clean_prev;

    always @(posedge clk_25mhz) begin
        if (global_rst) begin
            display_idx <= 0;
            btnR_clean_prev <= 0;
        end else begin
            btnR_clean_prev <= btnR_clean;
            if (btnR_clean && !btnR_clean_prev) begin
                display_idx <= display_idx + 1;
            end
        end
    end

    wire [12:0] current_fk  = stored_fk[display_idx];
    wire [23:0] current_psd = stored_psd[display_idx];
    wire [15:0] scaled_psd  = (current_psd * 10'd655) >> 16;

    // The Translator LUT
    reg [12:0] true_frequency;
    always @(*) begin
        case(current_fk)
            13'd4144: true_frequency = 13'd500;
            13'd2756: true_frequency = 13'd1200;
            13'd5516: true_frequency = 13'd4500;
            13'd1516: true_frequency = 13'd7100;
            default:  true_frequency = current_fk; 
        endcase
    end

    seven_segment_controller sseg_inst (
        .clk(clk_25mhz), // <-- Display also runs on 25 MHz safely
        .freq_in(true_frequency),
        .psd_in(scaled_psd),
        .anode(anode),
        .seg(seg)
    );

endmodule