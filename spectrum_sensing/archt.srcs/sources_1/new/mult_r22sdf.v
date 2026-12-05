`timescale 1 ns/ 1 ps

module mult_r22sdf#(
    parameter data_resolution = 8,
    parameter pipeline_num = 0
)(
    input                               sys_clk,
    input                               sys_nrst,
    input                               sys_en,
    
    input   [data_resolution-1 : 0]     din_r,
    input   [data_resolution-1 : 0]     din_i,
    
    // ALWAYS 17-bits from CORDIC (1 sign + 16 fractional)
    input   [16 : 0]                    tw_fac_r,
    input   [16 : 0]                    tw_fac_i,
    
    output  [data_resolution-1 : 0]     dout_r,
    output  [data_resolution-1 : 0]     dout_i
);
    
    // Calculate exact product width: Data Width + 17 bits
    localparam PROD_W = data_resolution + 17;
    
    wire    [PROD_W-1 : 0]       mul_r;
    wire    [PROD_W-1 : 0]       mul_i;
    wire    glb_rst = !sys_nrst;
    
    generate
        if(pipeline_num == 1)begin: BALANCE_PIPELINE
            reg       [PROD_W-1 : 0]     r_ac;
            reg       [PROD_W-1 : 0]     r_bd;
            reg       [PROD_W-1 : 0]     r_bc;
            reg       [PROD_W-1 : 0]     r_ad;
            
            always@(posedge sys_clk)begin
                if(glb_rst)begin
                    r_ac <= 'd0; r_bd <= 'd0; r_bc <= 'd0; r_ad <= 'd0;
                end else if(sys_en) begin
                    r_ac <= $signed(din_r) * $signed(tw_fac_r);
                    r_bd <= $signed(din_i) * $signed(tw_fac_i);
                    r_bc <= $signed(din_i) * $signed(tw_fac_r);
                    r_ad <= $signed(din_r) * $signed(tw_fac_i);
                end
            end
            
            assign mul_r = $signed(r_ac) - $signed(r_bd);
            assign mul_i = $signed(r_bc) + $signed(r_ad);
            
        end else if(pipeline_num == 2)begin: INTERMEDIATE_OUT_PIPELINE
            reg       [PROD_W-1 : 0]     r_ac;
            reg       [PROD_W-1 : 0]     r_bd;
            reg       [PROD_W-1 : 0]     r_bc;
            reg       [PROD_W-1 : 0]     r_ad;
            
            reg       [PROD_W : 0]       mul_r_r; // Extra bit for add/sub
            reg       [PROD_W : 0]       mul_i_r;
            
            always@(posedge sys_clk)begin
                if(glb_rst)begin
                    r_ac <= 'd0; r_bd <= 'd0; r_bc <= 'd0; r_ad <= 'd0;
                end else if(sys_en) begin
                    r_ac <= $signed(din_r) * $signed(tw_fac_r);
                    r_bd <= $signed(din_i) * $signed(tw_fac_i);
                    r_bc <= $signed(din_i) * $signed(tw_fac_r);
                    r_ad <= $signed(din_r) * $signed(tw_fac_i);
                end
            end
            
            always@(posedge sys_clk)begin
                if(glb_rst)begin
                    mul_r_r <= 'd0; mul_i_r <= 'd0;
                end else if(sys_en) begin
                    mul_r_r <= $signed(r_ac) - $signed(r_bd);
                    mul_i_r <= $signed(r_bc) + $signed(r_ad);
                end
            end
            
            assign mul_r = mul_r_r[PROD_W-1:0];
            assign mul_i = mul_i_r[PROD_W-1:0];
        
        end else if(pipeline_num == 3)begin: IO_INTER_PIPELINE
            reg     [data_resolution-1 : 0]     din_r_r;
            reg     [data_resolution-1 : 0]     din_i_r;
            reg     [16 : 0]                    tw_fac_r_r;
            reg     [16 : 0]                    tw_fac_i_r;
            
            reg       [PROD_W-1 : 0]     r_ac;
            reg       [PROD_W-1 : 0]     r_bd;
            reg       [PROD_W-1 : 0]     r_bc;
            reg       [PROD_W-1 : 0]     r_ad;
            
            reg       [PROD_W : 0]       mul_r_r;
            reg       [PROD_W : 0]       mul_i_r;
            
            always@(posedge sys_clk)begin
                if(glb_rst)begin
                    din_r_r <= 'd0; din_i_r <= 'd0; tw_fac_r_r <= 'd0; tw_fac_i_r <= 'd0;
                end else if(sys_en) begin
                    din_r_r <= din_r; din_i_r <= din_i; tw_fac_r_r <= tw_fac_r; tw_fac_i_r <= tw_fac_i;
                end
            end
            
            always@(posedge sys_clk)begin
                if(glb_rst)begin
                    r_ac <= 'd0; r_bd <= 'd0; r_bc <= 'd0; r_ad <= 'd0;
                end else if(sys_en) begin
                    r_ac <= $signed(din_r_r) * $signed(tw_fac_r_r);
                    r_bd <= $signed(din_i_r) * $signed(tw_fac_i_r);
                    r_bc <= $signed(din_i_r) * $signed(tw_fac_r_r);
                    r_ad <= $signed(din_r_r) * $signed(tw_fac_i_r);
                end
            end
            
            always@(posedge sys_clk)begin
                if(glb_rst)begin
                    mul_r_r <= 'd0; mul_i_r <= 'd0;
                end else if(sys_en) begin
                    mul_r_r <= $signed(r_ac) - $signed(r_bd);
                    mul_i_r <= $signed(r_bc) + $signed(r_ad);
                end
            end
            
            assign mul_r = mul_r_r[PROD_W-1:0];
            assign mul_i = mul_i_r[PROD_W-1:0];
            
        end else begin: NO_PIPELINE
            wire [PROD_W-1 : 0] w_ac = $signed(din_r) * $signed(tw_fac_r);
            wire [PROD_W-1 : 0] w_bd = $signed(din_i) * $signed(tw_fac_i);
            wire [PROD_W-1 : 0] w_bc = $signed(din_i) * $signed(tw_fac_r);
            wire [PROD_W-1 : 0] w_ad = $signed(din_r) * $signed(tw_fac_i);

            assign mul_r = $signed(w_ac) - $signed(w_bd);
            assign mul_i = $signed(w_bc) + $signed(w_ad);
        end
    endgenerate
    
    // Discard the 16 fractional bits perfectly
    assign dout_r = mul_r[16 +: data_resolution];
    assign dout_i = mul_i[16 +: data_resolution];
    
endmodule