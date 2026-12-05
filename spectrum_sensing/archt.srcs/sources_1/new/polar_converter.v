`timescale 1 ns/ 1 ps

module polar_converter#(
    parameter FFT_RES = 21,
    parameter CWSS_NB = 24,
    parameter PHASE_RES = 16
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,
    
    // Inputs from the 8192-point FFT
    input                           fft_ready,
    input      [FFT_RES-1:0]        din_r,
    input      [FFT_RES-1:0]        din_i,
    
    // Synchronized Outputs for Phase Averaging Block
    output                          out_ready,
    output     [CWSS_NB-1:0]        energy_out,
    output     [PHASE_RES-1:0]      phase_out
);

    // The PSD module takes 4 clock cycles
    wire [CWSS_NB-1:0] energy_raw;
    psd_energy #(
        .IN_WIDTH(FFT_RES),
        .OUT_WIDTH(CWSS_NB),
        .TRUNC_SHIFT(0)// Adjust this based on MATLAB profiling
    ) psd_inst (
        .sys_clk(sys_clk),
        .sys_nrst(sys_nrst),
        .sys_en(sys_en && fft_ready),
        .din_r(din_r),
        .din_i(din_i),
        .energy_out(energy_raw)
    );

    // The CORDIC takes 1 + 16 = 17 clock cycles
    cordic_vectoring #(
        .IN_WIDTH(FFT_RES),
        .PHASE_WIDTH(PHASE_RES),
        .STAGES(16)
    ) cordic_inst (
        .sys_clk(sys_clk),
        .sys_nrst(sys_nrst),
        .sys_en(sys_en && fft_ready),
        .din_r(din_r),
        .din_i(din_i),
        .phase_out(phase_out)
    );

    // Synchronization Delay Line (17 cycles - 4 cycles = 13 cycle delay)
    // We delay the Energy output and the Ready signal to match the Phase
    reg [CWSS_NB-1:0] energy_delay [0:12];
    reg               ready_delay  [0:16]; // Full 17-cycle delay for the valid flag
    integer i;

    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            for(i=0; i<13; i=i+1) energy_delay[i] <= 0;
            for(i=0; i<17; i=i+1) ready_delay[i]  <= 0;
        end else if (sys_en) begin
            // Shift Energy
            energy_delay[0] <= energy_raw;
            for(i=1; i<13; i=i+1) energy_delay[i] <= energy_delay[i-1];
            
            // Shift Ready Flag
            ready_delay[0] <= fft_ready;
            for(i=1; i<17; i=i+1) ready_delay[i] <= ready_delay[i-1];
        end
    end

    assign energy_out = energy_delay[12];
    assign out_ready  = ready_delay[16];

endmodule  


