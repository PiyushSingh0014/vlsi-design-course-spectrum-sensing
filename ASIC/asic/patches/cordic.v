`timescale 1 ns/ 1 ps
// Twiddle-factor CORDIC (rotation mode). Total latency = 17 clocks
// (1 for stage-0 capture, 16 rotation stages share x[1]..x[16], 1 output map).
module cordic#(
	parameter pipeline = 16
)(
	input				sys_clk,
	input				sys_nrst,
	input				sys_en,
	input	[15 : 0]	phase_in,
	output	[16 : 0]	eps,
	output	[16 : 0]	sin,
	output	[16 : 0]	cos
);
	localparam const_k = 16'h9b74;		// 0.607253 * 2^16

// -----------------------------------------------------------------------------
//  ASIC PATCH -- cordic.v.  ONE CHANGE, and it is not a change of behaviour.
//
//  The arctan constant table `rot` was a `reg` array filled by an `initial`
//  block and never written again.  On Xilinx that is free: `initial` on an
//  array becomes the LUT/FF INIT string, so the table really is in the
//  bitstream.  Genus has no INIT string to write it into, so it ignores the
//  `initial` entirely and the array ends up with NO DRIVER --
//
//      Warning : Undriven signal detected. [ELABUTL-125]
//              : Undriven bits of signal 'rot[0]' in module 'cordic_pipeline12'
//                in file './rtl/cordic.v' on line 71
//
//  -- which is not cosmetic.  An undriven net synthesises to a constant, so
//  every rotation constant becomes zero, z never moves, all 16 stages take the
//  same branch, and the CORDIC returns a number with no relation to the input
//  angle.  It simulates perfectly and is wrong in silicon: the worst failure
//  mode there is, because RTL simulation DOES execute `initial`.
//
//  The fix states the same thing in a form synthesis can see -- a `wire` array
//  with continuous drivers.  `rot` is read-only (nothing in this module ever
//  assigns it outside that `initial`), so a net with a constant driver is
//  exactly equivalent, at time 0 and after, in simulation and in the netlist.
//  Same name, same values, same order.  Nothing else in the file changes.
// -----------------------------------------------------------------------------
	wire 			[15 : 0]	rot			[15 : 0];

	assign	rot[0]		= 16'h2000;
	assign	rot[1]		= 16'h12e4;
	assign	rot[2]		= 16'h09fb;
	assign	rot[3]		= 16'h0511;
	assign	rot[4]		= 16'h028b;
	assign	rot[5]		= 16'h0145;
	assign	rot[6]		= 16'h00a3;
	assign	rot[7]		= 16'h0051;
	assign	rot[8]		= 16'h0028;
	assign	rot[9]		= 16'h0014;
	assign	rot[10]		= 16'h000a;
	assign	rot[11]		= 16'h0005;
	assign	rot[12]		= 16'h0003;
	assign	rot[13]		= 16'h0002;
	assign	rot[14]		= 16'h0001;
	assign	rot[15]		= 16'h0000;

	reg signed		[16 : 0]	eps_r;
	reg signed		[16 : 0]	sin_r;
	reg signed		[16 : 0]	cos_r;

	reg signed		[16 : 0]	x			[pipeline : 0];
	reg signed		[16 : 0]	y			[pipeline : 0];
	reg signed		[16 : 0]	z			[pipeline : 0];
	reg				[1 : 0]		quadrant	[pipeline : 0];

	always@(posedge sys_clk or negedge sys_nrst)begin
		if(!sys_nrst)begin
			x[0] <= 17'b0;
			y[0] <= 17'b0;
			z[0] <= 17'b0;
		end else begin
			if(sys_en)begin
				x[0] <= {1'b0, const_k};
				y[0] <= 17'b0;
				z[0] <= {3'b0,phase_in[13:0]};
			end
		end
	end

	always@(posedge sys_clk or negedge sys_nrst)begin
		if(!sys_nrst)begin
			x[1] <= 17'b0;
			y[1] <= 17'b0;
			z[1] <= 17'b0;
		end else begin
			if(sys_en)begin
				if(z[0][16])begin
					x[1] <= x[0] + y[0];
					y[1] <= x[0] - y[0];
					z[1] <= z[0] + rot[0];
				end else begin
					x[1] <= x[0] - y[0];
					y[1] <= x[0] + y[0];
					z[1] <= z[0] - rot[0];
				end
			end
		end
	end

	generate
		genvar j;
		for(j = 2; j <= pipeline; j = j + 1)begin : pipeline_comp_loop0
			always@(posedge sys_clk or negedge sys_nrst)begin
				if(!sys_nrst)begin
					x[j] <= 17'b0;
					y[j] <= 17'b0;
					z[j] <= 17'b0;
				end else begin
					if(sys_en)begin
						if(z[j-1][16])begin
							x[j] <= x[j-1] + (y[j-1]>>>(j-1));
							y[j] <= y[j-1] - (x[j-1]>>>(j-1));
							z[j] <= z[j-1] + rot[j-1];
						end else begin
							x[j] <= x[j-1] - (y[j-1]>>>(j-1));
							y[j] <= y[j-1] + (x[j-1]>>>(j-1));
							z[j] <= z[j-1] - rot[j-1];
						end
					end
				end
			end
		end
	endgenerate

	always@(posedge sys_clk or negedge sys_nrst)begin
		if(!sys_nrst)begin
			quadrant[0] <= 'b0;
		end else begin
			if(sys_en)begin
				quadrant[0] <= phase_in[15:14];
			end
		end
	end

	generate
		genvar i;
		for(i = 1; i <= pipeline; i = i + 1)begin : pipeline_loop0
			always@(posedge sys_clk or negedge sys_nrst)begin
				if(!sys_nrst)begin
					quadrant[i] <= 'b0;
				end else begin
					if(sys_en)begin
						quadrant[i] <= quadrant[i-1];
					end
				end
			end
		end
	endgenerate

	assign sin = sin_r;
	assign cos = cos_r;
	assign eps = eps_r;

	always@(posedge sys_clk or negedge sys_nrst)begin
		if(!sys_nrst)begin
			eps_r <= 'd0;
		end else begin
			if(sys_en)begin
				eps_r <= z[pipeline];
			end
		end
	end

	always@(posedge sys_clk or negedge sys_nrst)begin
		if(!sys_nrst)begin
			cos_r <= 'd0;
			sin_r <= 'd0;
		end else begin
			if(sys_en)begin
				case(quadrant[pipeline])
					2'b00:begin
						cos_r <= $signed(x[pipeline]);
						sin_r <= $signed(y[pipeline]);
					end
					2'b01:begin
						cos_r <= -$signed(y[pipeline]);
						sin_r <= $signed(x[pipeline]);
					end
					2'b10:begin
						cos_r <= -$signed(x[pipeline]);
						sin_r <= -$signed(y[pipeline]);
					end
					2'b11:begin
						cos_r <= $signed(y[pipeline]);
						sin_r <= -$signed(x[pipeline]);
					end
				endcase
			end
		end
	end
endmodule
