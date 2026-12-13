// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The core as sim/rp2350 configures it, its buses and interrupts through registers to
// two pins, so that it fits an FPGA's package and none of its logic is optimised away:
// a shift register feeds every input from din, every output is registered and folded
// into dout. Only for place and route, to time the core (docs/edf.md, "Cost").

`default_nettype none

module fmax_top (
	input  wire clk,
	input  wire rst_n,
	input  wire din,
	output reg  dout
);

localparam W_IN  = 1 + 1 + 32 + 1 + 1 + 1 + 32 + 52 + 1 + 1;
localparam W_OUT = 32 + 1 + 2 + 3 + 32 + 1 + 2 + 3 + 1 + 32;

reg  [W_IN-1:0]  in_q;
reg  [W_OUT-1:0] out_q;
wire [W_OUT-1:0] out_w;

always @ (posedge clk) begin
	in_q <= {in_q[W_IN-2:0], din};
	out_q <= out_w;
	dout <= ^out_q;
end

tb core (
	.clk       (clk),
	.rst_n     (rst_n),
	.i_haddr   (out_w[31:0]),
	.i_hwrite  (out_w[32]),
	.i_htrans  (out_w[34:33]),
	.i_hsize   (out_w[37:35]),
	.i_hready  (in_q[0]),
	.i_hresp   (in_q[1]),
	.i_hrdata  (in_q[33:2]),
	.d_haddr   (out_w[69:38]),
	.d_hwrite  (out_w[70]),
	.d_htrans  (out_w[72:71]),
	.d_hsize   (out_w[75:73]),
	.d_hexcl   (out_w[76]),
	.d_hready  (in_q[34]),
	.d_hresp   (in_q[35]),
	.d_hexokay (in_q[36]),
	.d_hwdata  (out_w[108:77]),
	.d_hrdata  (in_q[68:37]),
	.irq       (in_q[120:69]),
	.soft_irq  (in_q[121]),
	.timer_irq (in_q[122])
);

endmodule
