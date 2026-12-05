`timescale 1 ns / 1 ps

module median_estimator_m2#(
    parameter CWSS_NB = 24
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,

    input                           pu_present_1,
    input      [12:0]               fk_in_1,
    input      [CWSS_NB-1:0]        psd_in_1,

    input                           pu_present_2,
    input      [12:0]               fk_in_2,
    input      [CWSS_NB-1:0]        psd_in_2,

    output reg                      coop_pu_present,
    output reg [12:0]               coop_fk_out,
    output reg [CWSS_NB-1:0]        coop_psd_out
);

    reg [2:0]         valid_window_1, valid_window_2;
    reg [12:0]        latched_fk_1, latched_fk_2;
    reg [CWSS_NB-1:0] latched_psd_1, latched_psd_2;

    // Bypass registers on the cycle a new pulse arrives
    wire [12:0]        cur_fk_1  = pu_present_1 ? fk_in_1  : latched_fk_1;
    wire [12:0]        cur_fk_2  = pu_present_2 ? fk_in_2  : latched_fk_2;
    wire [CWSS_NB-1:0] cur_psd_1 = pu_present_1 ? psd_in_1 : latched_psd_1;
    wire [CWSS_NB-1:0] cur_psd_2 = pu_present_2 ? psd_in_2 : latched_psd_2;

    wire node1_ready = (valid_window_1 != 3'd0) || pu_present_1;
    wire node2_ready = (valid_window_2 != 3'd0) || pu_present_2;

    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            valid_window_1  <= 0; latched_fk_1  <= 0; latched_psd_1 <= 0;
            valid_window_2  <= 0; latched_fk_2  <= 0; latched_psd_2 <= 0;
            coop_pu_present <= 0; coop_fk_out   <= 0; coop_psd_out  <= 0;
        end else if (sys_en) begin
            if (pu_present_1) begin
                latched_fk_1  <= fk_in_1;
                latched_psd_1 <= psd_in_1;
            end
            if (pu_present_2) begin
                latched_fk_2  <= fk_in_2;
                latched_psd_2 <= psd_in_2;
            end

            if (node1_ready && node2_ready) begin
                if (cur_fk_1 == cur_fk_2) begin
                    coop_pu_present <= 1'b1;
                    coop_fk_out     <= cur_fk_1;
                    coop_psd_out    <= ({1'b0, cur_psd_1} + {1'b0, cur_psd_2}) >> 1;
                    valid_window_1  <= 3'd0;
                    valid_window_2  <= 3'd0;
                end else begin
                    coop_pu_present <= 1'b0;
                    coop_fk_out     <= 13'd0;
                    coop_psd_out    <= 0;
                    valid_window_1  <= {valid_window_1[1:0], pu_present_1};
                    valid_window_2  <= {valid_window_2[1:0], pu_present_2};
                end
            end else begin
                coop_pu_present <= 1'b0;
                valid_window_1  <= {valid_window_1[1:0], pu_present_1};
                valid_window_2  <= {valid_window_2[1:0], pu_present_2};
            end
        end
    end
endmodule