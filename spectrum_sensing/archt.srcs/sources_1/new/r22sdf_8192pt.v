`timescale 1 ns/ 1 ps

module r22sdf_8192pt#(
    parameter data_resolution   = 21,
    parameter inter_input_ff    = 1,
    parameter inter_output_ff   = 1,
    parameter dsp_ff_num        = 3 // Passed to core, but we use 0 for the front-end
)(
    input                               sys_clk,
    input                               sys_nrst,
    input                               sys_en,
    input   [data_resolution-1 : 0]     din_r,
    input   [data_resolution-1 : 0]     din_i,
    output  [data_resolution-1 : 0]     dout_r,
    output  [data_resolution-1 : 0]     dout_i,
    output                              out_ready
);

    wire core_ready;
    assign out_ready = core_ready;

    // Stage counter synchronized to the core's ready signal
    reg [12:0] stage_cnt;
    always @(posedge sys_clk or negedge sys_nrst) begin
        if(!sys_nrst) stage_cnt <= 13'd0;
        else if(core_ready && sys_en) stage_cnt <= stage_cnt + 13'd1;
    end

    wire sel_r2 = stage_cnt[12]; 

    // 1. Radix-2 Butterfly (Pipeline Latency = 0)
    wire [data_resolution-1:0] bf_out_r;
    wire [data_resolution-1:0] bf_out_i;

    bf2i#(
        .data_resolution(data_resolution),
        .delay_num(4096),
        .ff_in_en(0),    // Force 0 to align with core_4096 commutators
        .ff_out_en(0)    // Force 0 to align with core_4096 commutators
    ) bf2i_radix2_front(
        .sys_clk(sys_clk),
        .sys_nrst(sys_nrst),
        .sys_en(core_ready && sys_en),
        .sel(sel_r2),
        .din_r(din_r),
        .din_i(din_i),
        .dout_r(bf_out_r),
        .dout_i(bf_out_i)
    );

    // 2. "Look-Ahead" CORDIC Math
    // We advance the counter by 16 to account for the CORDIC's internal latency.
    wire [12:0] adv_cnt = stage_cnt + 13'd16;
    wire adv_sel = adv_cnt[12];
    
    // When sel == 1, we output SUMS (multiply by 1, so phase = 0)
    // When sel == 0, we output DIFFS (multiply by twiddle factor)
    wire [15:0] phase_in = (adv_sel == 1'b0) ? (- {adv_cnt[11:0], 3'b000}) : 16'd0;
    
    wire [16:0] tw_fac_r_17;
    wire [16:0] tw_fac_i_17;

    cordic#(
        .pipeline(16)
    ) cordic_8192(
        .sys_clk(sys_clk),
        .sys_nrst(sys_nrst),
        .sys_en(core_ready && sys_en), 
        .phase_in(phase_in),
        .cos(tw_fac_r_17),
        .sin(tw_fac_i_17),
        .eps()
    );

    //wire [data_resolution:0] tw_fac_r_ext = { {(data_resolution + 1 - 17){tw_fac_r_17[16]}}, tw_fac_r_17 };
   // wire [data_resolution:0] tw_fac_i_ext = { {(data_resolution + 1 - 17){tw_fac_i_17[16]}}, tw_fac_i_17 };

    // 3. Multiplier (Pipeline Latency = 0)
    wire [data_resolution-1:0] mul_out_r;
    wire [data_resolution-1:0] mul_out_i;

    mult_r22sdf#(
        .data_resolution(data_resolution),
        .pipeline_num(0) // FORCE 0 to guarantee perfect alignment with core_4096
    ) mult_radix2_front(
        .sys_clk(sys_clk),
        .sys_nrst(sys_nrst),
        .sys_en(core_ready && sys_en),
        .din_r(bf_out_r),
        .din_i(bf_out_i),
        .tw_fac_r(tw_fac_r_17),
        .tw_fac_i(tw_fac_i_17),
        .dout_r(mul_out_r),
        .dout_i(mul_out_i)
    );

    // 4. Feed into 4096 Core perfectly aligned
    r22sdf_4096pt#(
        .data_resolution(data_resolution),
        .inter_input_ff(inter_input_ff),
        .inter_output_ff(inter_output_ff),
        .dsp_ff_num(dsp_ff_num)
    ) core_4096(
        .sys_clk(sys_clk),
        .sys_nrst(sys_nrst),
        .sys_en(sys_en), // Must remain ungated here so it can warm up
        .din_r(mul_out_r),
        .din_i(mul_out_i),
        .dout_r(dout_r),
        .dout_i(dout_i),
        .out_ready(core_ready)
    );

endmodule