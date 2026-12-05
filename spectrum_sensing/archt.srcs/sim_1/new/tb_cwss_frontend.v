`timescale 1ns / 1ps

module tb_cwss_frontend;

    parameter N = 8192;
    parameter DATA_RES = 21;
    
    reg clk;
    reg rst_n;
    reg en;
    
    reg [DATA_RES-1:0] din_r;
    reg [DATA_RES-1:0] din_i;
    
    wire out_ready;
    wire [23:0] energy_out;
    wire [15:0] phase_out;

    reg [15:0] input_mem [0:N-1]; 
    integer file_out;
    integer i;

    // Instantiate the completely connected Front-End
    cwss_frontend dut (
        .sys_clk(clk),
        .sys_nrst(rst_n),
        .sys_en(en),
        .din_r(din_r),
        .din_i(din_i),
        .out_ready(out_ready),
        .energy_out(energy_out),
        .phase_out(phase_out)
    );

    always #5 clk = ~clk;

    initial begin
        clk = 0; rst_n = 0; en = 0;
        din_r = 0; din_i = 0;
        
        // 1. ABSOLUTE PATH FIX: Forces Vivado to read the real data
        $readmemh("D:/internship/codes/fft_input_stimulus.hex", input_mem);
        
        // Ensure this points to the exact same folder!
        file_out = $fopen("D:/internship/codes/psd_vivado_output.txt", "w");
        
        #100;
        rst_n = 1;
        
        #1000;
        en = 1;

        // 2. SYNCHRONIZATION FIX: Wait directly for the FFT core to be ready!
        wait(dut.fft_ready == 1'b1);
        @(posedge clk);
        
        // Stream 1 Frame
        for (i = 0; i < N; i = i + 1) begin
            din_r = {{13{input_mem[i][15]}}, input_mem[i][15:8]};
            din_i = {{13{input_mem[i][7]}},  input_mem[i][7:0]};
            @(posedge clk);
        end
        
        din_r = 0; din_i = 0;
        
        for (i = 0; i < N + 4000; i = i + 1) begin
            @(posedge clk);
        end
        
        $fclose(file_out);
        $display("Simulation Complete.");
        $stop;
    end

    // Capture the Energy (PSD) Output
    always @(posedge clk) begin
        // Only capture data when the polar converter is actually outputting valid data
        if (rst_n && out_ready) begin
            $fdisplay(file_out, "%d", energy_out);
        end
    end

endmodule