// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The SoC on a Colorlight i9 v7.2 (LFE5U-45F): its 25 MHz oscillator through a PLL to
// 12.5 MHz, below the core's highest frequency on this FPGA (docs/edf.md, "Cost"). The
// figures measured are in cycles, which the frequency does not change. The LED blinks
// at about 1.5 Hz once the PLL locks, to show the bitstream runs.

`default_nettype none

module top (
	input  wire clk25,
	output wire led_n
);

wire clk;
wire locked;

pll_25_12m5 pll (
	.clkin   (clk25),
	.clkout0 (clk),
	.locked  (locked)
);

// A reset held for 16 cycles once the PLL locks.
reg [4:0] por = 5'd0;
always @ (posedge clk)
	if (!locked)
		por <= 5'd0;
	else if (!por[4])
		por <= por + 5'd1;
wire rst_n = por[4];

soc #(
	.DTM ("ECP5")
) soc (
	.clk   (clk),
	.rst_n (rst_n)
);

reg [22:0] blink = 23'd0;
always @ (posedge clk)
	blink <= blink + 23'd1;
assign led_n = !(blink[22] && rst_n);

endmodule
