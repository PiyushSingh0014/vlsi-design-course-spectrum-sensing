`timescale 1 ns / 1 ps

module cwss_m2_system_top#(
    parameter DATA_RES = 8,
    parameter CWSS_NB = 16
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,
    
    // Independent Data Stream for Node 1
    input   [DATA_RES-1 : 0]        din_r_1,
    input   [DATA_RES-1 : 0]        din_i_1,

    // Independent Data Stream for Node 2
    input   [DATA_RES-1 : 0]        din_r_2,
    input   [DATA_RES-1 : 0]        din_i_2,
    
    // Final Cooperative Outputs
    output                          coop_pu_present,
    output  [12:0]                  coop_fk_out,
    output  [CWSS_NB-1:0]           coop_psd_out,
    
    // NEW: System-Level Power Save Trigger
    output                          coop_early_stop
);

    // Wires for Node 1
    wire pu_present_1;
    wire [12:0] fk_out_1;
    wire [CWSS_NB-1:0] psd_out_1;
    wire early_stop_1;

    // Wires for Node 2
    wire pu_present_2;
    wire [12:0] fk_out_2;
    wire [CWSS_NB-1:0] psd_out_2;
    wire early_stop_2;

    // ---------------------------------------------------------
    // INSTANTIATE NODE 1 
    // ---------------------------------------------------------
    cwss_node_top #( .DATA_RES(DATA_RES), .CWSS_NB(CWSS_NB) ) node_1 (
        .sys_clk(sys_clk), 
        .sys_nrst(sys_nrst), 
        .sys_en(sys_en), 
        .din_r(din_r_1), 
        .din_i(din_i_1),
        .final_pu_present(pu_present_1),
        .final_fk_out(fk_out_1),
        .final_psd_out(psd_out_1),
        .early_stop_out(early_stop_1)
    );

    // ---------------------------------------------------------
    // INSTANTIATE NODE 2 
    // ---------------------------------------------------------
    cwss_node_top #( .DATA_RES(DATA_RES), .CWSS_NB(CWSS_NB) ) node_2 (
        .sys_clk(sys_clk), 
        .sys_nrst(sys_nrst), 
        .sys_en(sys_en), 
        .din_r(din_r_2), 
        .din_i(din_i_2),
        .final_pu_present(pu_present_2),
        .final_fk_out(fk_out_2),
        .final_psd_out(psd_out_2),
        .early_stop_out(early_stop_2)
    );

    // ---------------------------------------------------------
    // INSTANTIATE THE FUSION CENTER (Median Estimator)
    // ---------------------------------------------------------
    median_estimator_m2 #( .CWSS_NB(CWSS_NB) ) median_inst (
        .sys_clk(sys_clk),
        .sys_nrst(sys_nrst),
        .sys_en(sys_en),
        .pu_present_1(pu_present_1),
        .fk_in_1(fk_out_1),
        .psd_in_1(psd_out_1),
        .pu_present_2(pu_present_2),
        .fk_in_2(fk_out_2),
        .psd_in_2(psd_out_2),
        .coop_pu_present(coop_pu_present),
        .coop_fk_out(coop_fk_out),
        .coop_psd_out(coop_psd_out)
    );
    
    // Unifies the early stop request. If either node has verified a strong SNR, shut down both ADCs.
    assign coop_early_stop = early_stop_1 | early_stop_2;

endmodule