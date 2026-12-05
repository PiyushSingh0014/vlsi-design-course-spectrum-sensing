`timescale 1ns / 1ps

module tb_r22sdf_8192pt;

    // Parameters
    parameter N = 8192;
    parameter DATA_RES = 21;
    
    // Testbench Signals
    reg clk;
    reg rst_n;
    reg en;
    
    reg [DATA_RES-1:0] din_r;
    reg [DATA_RES-1:0] din_i;
    
    wire [DATA_RES-1:0] dout_r;
    wire [DATA_RES-1:0] dout_i;

    // File I/O Variables
    // 16-bit wide array to hold packed 8-bit Real and 8-bit Imaginary data
    reg [15:0] input_mem [0:N-1]; 
    integer file_out;
    integer i;
    integer output_cnt;
    wire ready;
    // Instantiate the Device Under Test (DUT)
    r22sdf_8192pt #(
        .data_resolution(DATA_RES),
        .inter_input_ff(1),
        .inter_output_ff(1),
        .dsp_ff_num(3)
    ) dut (
        .sys_clk(clk),
        .sys_nrst(rst_n),
        .sys_en(en),
        .din_r(din_r),
        .din_i(din_i),
        .dout_r(dout_r),
        .dout_i(dout_i),
        .out_ready(ready)
    );

    // Clock Generation (100 MHz)
    always #5 clk = ~clk;

    initial begin
        // Initialize Signals
        clk = 0;
        rst_n = 0;
        en = 0;
        din_r = 0;
        din_i = 0;
        output_cnt = 0;
        
        // Load MATLAB Hex File (Verilog-2001 standard memory read)
        $readmemh("fft_input_stimulus.hex", input_mem);
        
        // Open Output File (Verilog-2001 standard file open)
        file_out = $fopen("fft_vivado_output.txt", "w");
        
        // Reset Sequence
        #100;
        rst_n = 1;
        
        // Allow CORDIC pipeline to initialize
        #100;
        en = 1;

        wait(ready == 1'b1);
        @(posedge clk);
        
        // Stream Data into FFT
        for (i = 0; i < N; i = i + 1) begin
            // Extract 8-bit Real/Imag, sign-extend to 21 bits using Verilog replication operator
            din_r = {{13{input_mem[i][15]}}, input_mem[i][15:8]};
            din_i = {{13{input_mem[i][7]}},  input_mem[i][7:0]};
            @(posedge clk);
        end
        
        // Feed zeros to flush the pipeline (Latency is ~N clock cycles)
        din_r = 0;
        din_i = 0;
        
        for (i = 0; i < N + 4000; i = i + 1) begin
            @(posedge clk);
        end
        
        $fclose(file_out);
        $display("Simulation Complete.");
        $stop;
    end

    // Output Capture Block
    always @(posedge clk) begin
        if (rst_n && en) begin
            // Write output as signed decimal strings for MATLAB parsing
            $fdisplay(file_out, "%d %d", $signed(dout_r), $signed(dout_i));
            output_cnt = output_cnt + 1;
        end
    end

endmodule