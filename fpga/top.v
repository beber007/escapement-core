// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The SoC on a board with a 25 MHz oscillator, as the ULX3S: the clock through a PLL
// to 12.5 MHz, below the core's highest frequency on an ECP5
// (docs/edf.md, "Cost"). The figures measured are in cycles, which the frequency does
// not change. The LED blinks at about 1.5 Hz once the PLL locks, to show the bitstream
// runs; LED_ON is the level that lights it.

`default_nettype none

module top #(
	parameter LED_ON = 1
) (
	input  wire clk25,
	output wire led,
	output wire ftdi_rxd,    // to the USB serial chip's RX: the console's output
	input  wire ftdi_txd     // from its TX: the console's input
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
	.clk     (clk),
	.rst_n   (rst_n),
	.uart_tx (ftdi_rxd),
	.uart_rx (ftdi_txd)
);

reg [22:0] blink = 23'd0;
always @ (posedge clk)
	blink <= blink + 23'd1;
assign led = (blink[22] && rst_n) == (LED_ON != 0);

endmodule
