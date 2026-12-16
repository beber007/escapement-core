// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The SoC on a board with a 25 MHz oscillator, as the ULX3S: the clock through a PLL,
// soc_pll, which the Makefile generates for the SoC's clock (clock.mk, 18.75 MHz unless
// set), below the core's highest frequency on an ECP5 (docs/edf.md, "Cost"). The
// figures measured are in cycles, which the frequency does not change. The LED blinks
// at about 2.2 Hz at 18.75 MHz once the PLL locks, to show the bitstream runs; LED_ON is
// the level that lights it. The I2C buses are open drain, the pins
// pulled up inside the FPGA; a Grove hub's own pull-ups do better at 100 kHz.
//
// GPIO 25, 2, 3 and 4, those Escapement's examples drive on a Pico 2 (the LED, two
// flags and the probe), light leds 1 to 4 and come out on gp[2] to gp[5] of the header
// J1, for a logic analyser.
//
// The buttons FIRE1, FIRE2, UP, DOWN, LEFT and RIGHT, btn[1] to btn[6], high when
// pressed, are GPIO 10 to 15 for SIO's GPIO_IN, undebounced. btn[0], the power button,
// is left to the board.

`default_nettype none

module top #(
	parameter LED_ON = 1
) (
	input  wire clk25,
	output wire led,
	output wire [3:0] leds,  // led[1] to led[4]: GPIO 25, 2, 3 and 4
	output wire [3:0] gp,    // gp[2] to gp[5]: the same
	output wire ftdi_rxd,    // to the USB serial chip's RX: the console's output
	input  wire ftdi_txd,    // from its TX: the console's input
	input  wire [6:1] btn,   // GPIO 10 to 15
	inout  wire i2c0_sda,
	inout  wire i2c0_scl,
	inout  wire i2c1_sda,
	inout  wire i2c1_scl
);

wire clk;
wire locked;

soc_pll pll (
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

wire [1:0]  scl_low, sda_low;
wire [31:0] gpio;
wire [3:0]  shown = {gpio[4], gpio[3], gpio[2], gpio[25]};

soc #(
	.DTM ("ECP5")
) soc (
	.clk     (clk),
	.rst_n   (rst_n),
	.uart_tx     (ftdi_rxd),
	.uart_rx     (ftdi_txd),
	.gpio        (gpio),
	.pins        ({16'h0, btn, 10'h0}),
	.i2c_scl_low (scl_low),
	.i2c_sda_low (sda_low),
	.i2c_scl_in  ({i2c1_scl, i2c0_scl}),
	.i2c_sda_in  ({i2c1_sda, i2c0_sda})
);

assign i2c0_scl = scl_low[0] ? 1'b0 : 1'bz;
assign i2c0_sda = sda_low[0] ? 1'b0 : 1'bz;
assign i2c1_scl = scl_low[1] ? 1'b0 : 1'bz;
assign i2c1_sda = sda_low[1] ? 1'b0 : 1'bz;

reg [22:0] blink = 23'd0;
always @ (posedge clk)
	blink <= blink + 23'd1;
assign led = (blink[22] && rst_n) == (LED_ON != 0);
assign leds = LED_ON != 0 ? shown : ~shown;
assign gp = shown;

endmodule
