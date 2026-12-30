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
// J1, for a logic analyser. GPIO 15 and 20, those the tour of escapement-forth's web
// page drives, light leds 5 and 6.
//
// The buttons FIRE1, FIRE2, UP, DOWN, LEFT and RIGHT, btn[1] to btn[6], high when
// pressed, are GPIO 10 to 15 for SIO's GPIO_IN and IO_BANK0's interrupts, undebounced.
// GPIO 9 is high while the console is over Bluetooth (soc_link.v). btn[0], the power
// button, is left to the board. FIRE1 held as the cores leave reset
// keeps core 0 from booting the flash's image (rom.S).
//
// A pin given to PWM by its FUNCSEL carries its slice's channel instead: led 1 and
// gp[2], GPIO 25, are slice 4's B; GPIO 2, 3 and 4 slice 1's A and B and slice 2's A.
//
// SPI0 is on gp[6] (TX, the data out), gn[6] (RX, the data in, pulled up), gp[7] (SCK)
// and gn[7] (CSn) of J1: a jumper across gp[6] and gn[6] loops it on itself.
//
// The SPI flash the bitstream is loaded from, once the FPGA is configured: SCK through
// USRMCLK, the only way to its pin; WP# and HOLD# held high, single width only. The
// SDRAM: its clock the SoC's, inverted by an output DDR register, so that it takes each
// command in the middle of the cycle the SoC sends it in (soc_sdram.v); DQ driven while
// the SoC writes.

`default_nettype none

module top #(
	parameter LED_ON = 1
) (
	input  wire clk25,
	output wire led,
	output wire [5:0] leds,  // led[1] to led[6]: GPIO 25, 2, 3, 4, 15 and 20
	output wire [3:0] gp,    // gp[2] to gp[5]: the first four
	output wire ftdi_rxd,    // to the USB serial chip's RX: the console's output
	input  wire ftdi_txd,    // from its TX: the console's input
	input  wire ftdi_ndtr,   // its DTR, low while raised (soc_link.v)
	output wire wifi_rxd,    // to the ESP32's RX: the console's output
	input  wire wifi_txd,    // from its TX: the console's input, over Bluetooth
	input  wire wifi_linked, // its GPIO 27, or 17 on a v3.0.x: a page listens
	input  wire [2:0] wifi_start,   // not read: its enable and GPIO 0, pulled up (the .lpf)
	input  wire [6:1] btn,   // GPIO 10 to 15
	output wire spi0_sck,
	output wire spi0_tx,
	output wire spi0_csn,
	input  wire spi0_rx,
	inout  wire i2c0_sda,
	inout  wire i2c0_scl,
	inout  wire i2c1_sda,
	inout  wire i2c1_scl,
	output wire flash_csn,
	output wire flash_mosi,
	input  wire flash_miso,
	output wire flash_wpn,
	output wire flash_holdn,
	output wire sdram_clk,
	output wire sdram_cke,
	output wire sdram_csn,
	output wire sdram_wen,
	output wire sdram_rasn,
	output wire sdram_casn,
	output wire [12:0] sdram_a,
	output wire [1:0]  sdram_ba,
	output wire [1:0]  sdram_dqm,
	inout  wire [15:0] sdram_d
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
wire        flash_sck;
wire [15:0] sdram_dq_o;
wire        sdram_dq_oe;
wire [31:0] gpio;
wire [5:0]  shown = {gpio[20], gpio[15], gpio[4], gpio[3], gpio[2], gpio[25]};

wire uart_tx, uart_rx, linked;

soc_link link (
	.clk        (clk),
	.rst_n      (rst_n),
	.uart_tx    (uart_tx),
	.uart_rx    (uart_rx),
	.linked     (linked),
	.usb_dtr_n  (ftdi_ndtr),
	.usb_rx     (ftdi_rxd),
	.usb_tx     (ftdi_txd),
	.esp_linked (wifi_linked),
	.esp_rx     (wifi_rxd),
	.esp_tx     (wifi_txd)
);

soc #(
	.DTM ("ECP5")
) soc (
	.clk     (clk),
	.rst_n   (rst_n),
	.uart_tx     (uart_tx),
	.uart_rx     (uart_rx),
	.gpio        (gpio),
	.pins        ({16'h0, btn, linked, 9'h0}),
	.spi_sck     (spi0_sck),
	.spi_tx      (spi0_tx),
	.spi_csn     (spi0_csn),
	.spi_rx      (spi0_rx),
	.i2c_scl_low (scl_low),
	.i2c_sda_low (sda_low),
	.i2c_scl_in  ({i2c1_scl, i2c0_scl}),
	.i2c_sda_in  ({i2c1_sda, i2c0_sda}),
	.flash_csn   (flash_csn),
	.flash_sck   (flash_sck),
	.flash_mosi  (flash_mosi),
	.flash_miso  (flash_miso),
	.sdram_cke   (sdram_cke),
	.sdram_csn   (sdram_csn),
	.sdram_rasn  (sdram_rasn),
	.sdram_casn  (sdram_casn),
	.sdram_wen   (sdram_wen),
	.sdram_ba    (sdram_ba),
	.sdram_a     (sdram_a),
	.sdram_dqm   (sdram_dqm),
	.sdram_dq_o  (sdram_dq_o),
	.sdram_dq_oe (sdram_dq_oe),
	.sdram_dq_i  (sdram_d)
);

USRMCLK usrmclk (
	.USRMCLKI  (flash_sck),
	.USRMCLKTS (1'b0)
);
assign flash_wpn = 1'b1;
assign flash_holdn = 1'b1;

ODDRX1F sdram_clock (
	.SCLK (clk),
	.RST  (1'b0),
	.D0   (1'b0),
	.D1   (1'b1),
	.Q    (sdram_clk)
);
assign sdram_d = sdram_dq_oe ? sdram_dq_o : 16'hzzzz;

assign i2c0_scl = scl_low[0] ? 1'b0 : 1'bz;
assign i2c0_sda = sda_low[0] ? 1'b0 : 1'bz;
assign i2c1_scl = scl_low[1] ? 1'b0 : 1'bz;
assign i2c1_sda = sda_low[1] ? 1'b0 : 1'bz;

reg [22:0] blink = 23'd0;
always @ (posedge clk)
	blink <= blink + 23'd1;
assign led = (blink[22] && rst_n) == (LED_ON != 0);
assign leds = LED_ON != 0 ? shown : ~shown;
assign gp = shown[3:0];

endmodule
