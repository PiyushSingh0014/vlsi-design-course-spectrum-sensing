`timescale 1 ns / 1 ps

module final_decision_unit#(
    parameter PSD_THRESHOLD = 16'd2000, // RAISED: Completely kills the 50k noise spikes!
    parameter CWSS_NB = 24
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,

    input                           pu_valid_in,
    input      [12:0]               fk_address_in,
    input      [12:0]               bin_idx_in,

    output reg [12:0]               psd_read_addr_out,
    input      [CWSS_NB-1:0]        psd_energy_in,

    output reg                      final_pu_present,
    output reg [12:0]               final_fk_out,
    output reg [CWSS_NB-1:0]        final_psd_out
);

    reg pu_valid_d1, pu_valid_d2, pu_valid_d3;
    reg [12:0] fk_address_d1, fk_address_d2, fk_address_d3;

    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            psd_read_addr_out <= 0;
            pu_valid_d1       <= 0; fk_address_d1     <= 0;
            pu_valid_d2       <= 0; fk_address_d2     <= 0;
            pu_valid_d3       <= 0; fk_address_d3     <= 0;
            final_pu_present  <= 0; final_fk_out      <= 0; final_psd_out <= 0;
        end else if (sys_en) begin
            
            psd_read_addr_out <= bin_idx_in; 
            pu_valid_d1       <= pu_valid_in;
            fk_address_d1     <= fk_address_in;
            
            pu_valid_d2       <= pu_valid_d1;
            fk_address_d2     <= fk_address_d1;

            pu_valid_d3       <= pu_valid_d2;
            fk_address_d3     <= fk_address_d2;
            
            if (pu_valid_d3) begin
                if (psd_energy_in > PSD_THRESHOLD) begin
                    final_pu_present <= 1'b1;        
                    final_fk_out     <= fk_address_d3; 
                end else begin
                    final_pu_present <= 1'b0;        
                    final_fk_out     <= 13'd0;
                end
                final_psd_out <= psd_energy_in; 
                
            end else begin
                final_pu_present <= 1'b0;
                final_fk_out     <= 13'd0;
                final_psd_out    <= 0;
            end
        end
    end
endmodule