// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// soc_link: which line the console listens to, for each state of the USB port and of the
// Bluetooth connection; the ESP32's log at its start kept out; its line held low while
// the USB's DTR is raised; and no start bit as it changes, the lines at rest.

`timescale 1ns/1ps
`default_nettype none

module tb_link;

reg clk = 1'b0;
always #5 clk = !clk;
reg rst_n = 1'b0;

reg  uart_tx = 1'b1, usb_dtr_n = 1'b1, usb_tx = 1'b1, esp_linked = 1'b0, esp_tx = 1'b1;
wire uart_rx, linked, usb_rx, esp_rx;

soc_link link (
	.clk(clk), .rst_n(rst_n),
	.uart_tx(uart_tx), .uart_rx(uart_rx), .linked(linked),
	.usb_dtr_n(usb_dtr_n), .usb_rx(usb_rx), .usb_tx(usb_tx),
	.esp_linked(esp_linked), .esp_rx(esp_rx), .esp_tx(esp_tx)
);

integer errors = 0;
task check(input ok, input [8*56-1:0] what);
	if (ok !== 1'b1) begin   // an unknown too
		errors = errors + 1;
		$display("FAIL: %0s", what);
	end
endtask

// The lines from the board change between two edges of the clock.
task settle;
	begin
		repeat (8) @(posedge clk);
		#3;
	end
endtask

integer falls = 0;
always @ (negedge uart_rx) falls = falls + 1;

// heard: What the console hears of a low on each line, and what each line gets of its own.
task heard(input usb, input esp, input to_esp, input [8*24-1:0] when);
	begin
		usb_tx = 1'b0; settle;
		check(uart_rx == !usb, {when, ": the USB's line"});
		usb_tx = 1'b1; settle;
		esp_tx = 1'b0; settle;
		check(uart_rx == !esp, {when, ": the ESP32's line"});
		esp_tx = 1'b1; settle;
		check(usb_rx && esp_rx == to_esp, {when, ": the lines out, at rest"});
		uart_tx = 1'b0; settle;
		check(!usb_rx && !esp_rx, {when, ": the lines out, low"});
		uart_tx = 1'b1; settle;
	end
endtask

initial begin
	settle;
	check(uart_rx && !linked && esp_rx, "at rest in reset");
	rst_n = 1'b1; settle;

	// Nobody: the USB's line, for a terminal that leaves DTR alone.
	heard(1, 0, 1, "nobody");
	check(!linked, "nobody: not linked");

	// Bluetooth alone.
	esp_linked = 1'b1; settle;
	check(linked, "Bluetooth: linked");
	heard(0, 1, 1, "Bluetooth");

	// The USB port opened meanwhile takes the console, and holds the ESP32's line low.
	usb_dtr_n = 1'b0; settle;
	check(!linked, "both: not linked");
	heard(1, 0, 0, "both");
	esp_linked = 1'b0; settle;
	heard(1, 0, 0, "the USB");

	// Closed: a new connection is taken again.
	usb_dtr_n = 1'b1; settle;
	check(esp_rx, "closed: the ESP32's line let go");
	esp_linked = 1'b1; settle;
	check(linked, "closed: linked again");
	esp_linked = 1'b0; settle;

	// Each change with the lines at rest: the console sees no start bit.
	falls = 0;
	esp_linked = 1'b1; settle;
	usb_dtr_n = 1'b0; settle;
	usb_dtr_n = 1'b1; settle;
	esp_linked = 1'b0; settle;
	check(falls == 0, "no pulse as the console changes line");

	if (errors == 0)
		$display("ok");
	else begin
		$display("FAIL: %0d errors", errors);
		$fatal;
	end
	$finish(0);
end

endmodule
