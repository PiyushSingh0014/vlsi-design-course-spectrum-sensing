module cwss_frontend#(
    parameter DATA_RES = 21,
    parameter CWSS_NB = 24,
    parameter PHASE_RES = 16
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,
    
    input   [DATA_RES-1 : 0]        din_r,
    input   [DATA_RES-1 : 0]        din_i,
    
    output                          out_ready,
    output  [CWSS_NB-1 : 0]         energy_out,
    output  [PHASE_RES-1 : 0]       phase_out
);

    wire [DATA_RES-1:0] fft_out_r;
    wire [DATA_RES-1:0] fft_out_i;
    wire                fft_ready;

    // THE CONJUGATE TRICK (Part 1): Negate Imaginary Input
    wire [DATA_RES-1:0] conj_din_i = -$signed(din_i);

    // 1. The 8192-point Core (Treating it as a Black-Box IFFT)
    r22sdf_8192pt #(
        .data_resolution(DATA_RES),
        .inter_input_ff(1),
        .inter_output_ff(1),
        .dsp_ff_num(3)
    ) fft_inst (
        .sys_clk(sys_clk),
        .sys_nrst(sys_nrst),
        .sys_en(sys_en),
        .din_r(din_r),
        .din_i(conj_din_i), // <--- Feed negated input
        .dout_r(fft_out_r),
        .dout_i(fft_out_i),
        .out_ready(fft_ready)
    );

    // THE CONJUGATE TRICK (Part 2): Negate Imaginary Output
    wire [DATA_RES-1:0] conj_fft_out_i = -$signed(fft_out_i);

    // 2. The Polar Converter (Energy & Phase)
    polar_converter #(
        .FFT_RES(DATA_RES),
        .CWSS_NB(CWSS_NB),
        .PHASE_RES(PHASE_RES)
    ) polar_inst (
        .sys_clk(sys_clk),
        .sys_nrst(sys_nrst),
        .sys_en(sys_en),
        .fft_ready(fft_ready),
        .din_r(fft_out_r),
        .din_i(conj_fft_out_i), // <--- Feed negated output
        .energy_out(energy_out),
        .phase_out(phase_out),
        .out_ready(out_ready)
    );

endmodule