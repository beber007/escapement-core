// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The USB port wired to the ESP32 of a ULX3S v3.1.x, to read and write its flash with
// esptool (esp32/README.md): make -C fpga passthru. Not the SoC: loaded in its place,
// and lost at power off.
//
// DTR and RTS, active low here, drive the ESP32's enable and GPIO 0 as esptool expects:
// RTS alone resets it, DTR alone holds GPIO 0 low, for its ROM's loader. The board's
// resistors pull both up, so each is driven low or let go.

`default_nettype none

module passthru (
	input  wire ftdi_txd,
	output wire ftdi_rxd,
	input  wire ftdi_ndtr,
	input  wire ftdi_nrts,
	input  wire wifi_txd,
	output wire wifi_rxd,
	inout  wire wifi_en,
	inout  wire wifi_gpio0
);

assign wifi_rxd = ftdi_txd;
assign ftdi_rxd = wifi_txd;
assign wifi_en    = !ftdi_nrts && ftdi_ndtr ? 1'b0 : 1'bz;
assign wifi_gpio0 = !ftdi_ndtr && ftdi_nrts ? 1'b0 : 1'bz;

endmodule
