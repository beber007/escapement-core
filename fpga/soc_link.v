// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The console's serial line, shared between the board's USB serial chip and its ESP32,
// which carries it over Bluetooth LE (esp32/). It follows the Pico W's console: the
// console is on the USB while its DTR is raised, else over Bluetooth while a page listens
// there, else on the USB, for a terminal that leaves DTR alone.
//
//   usb_dtr_n    the serial chip's DTR, low while raised, as a terminal does
//   esp_linked   high while a page is connected to the ESP32 and listens. Low, the
//                ESP32's line is not listened to: its ROM writes its own log there when
//                it starts
//   esp_rx       held low while the USB's DTR is raised, a break that no byte makes: the
//                ESP32 then disconnects a page that listens
//   linked       the console is over Bluetooth
//
// The lines from the board are not of this clock. uart_rx is a register, so that
// the switch gives no glitch, and soc_uart synchronises it again.

`default_nettype none

module soc_link (
	input  wire clk,
	input  wire rst_n,

	input  wire uart_tx,
	output reg  uart_rx,
	output reg  linked,

	input  wire usb_dtr_n,
	output wire usb_rx,
	input  wire usb_tx,

	input  wire esp_linked,
	output reg  esp_rx,
	input  wire esp_tx
);

reg [1:0] dtr_n_q, linked_q, usb_q, esp_q;
wire usb_open = !dtr_n_q[1];

assign usb_rx = uart_tx;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		dtr_n_q <= 2'b11;
		linked_q <= 2'b00;
		usb_q <= 2'b11;
		esp_q <= 2'b11;
		linked <= 1'b0;
		uart_rx <= 1'b1;
		esp_rx <= 1'b1;
	end else begin
		dtr_n_q <= {dtr_n_q[0], usb_dtr_n};
		linked_q <= {linked_q[0], esp_linked};
		usb_q <= {usb_q[0], usb_tx};
		esp_q <= {esp_q[0], esp_tx};
		linked <= linked_q[1] && !usb_open;
		uart_rx <= linked ? esp_q[1] : usb_q[1];
		esp_rx <= uart_tx && !usb_open;
	end
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
