// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// soc_uart, its tx looped to its rx: the bit time from IBRD and FBRD, the FIFOs and
// their flags, TXFF at 32 bytes and not before, and each interrupt as Escapement's
// driver (Escapement_UART.c) takes it: receive at the trigger level, receive timeout,
// transmit as the FIFO drains, overrun.

`timescale 1ns/1ps
`default_nettype none

module tb_uart;

reg clk = 1'b0;
always #5 clk = !clk;
reg rst_n = 1'b0;

reg         hsel = 1'b0, hwrite = 1'b0;
reg  [31:0] haddr = 32'h0, hwdata = 32'h0;
reg  [1:0]  htrans = 2'b00;
wire [31:0] hrdata;
wire        hready_resp, hresp, irq, line;

soc_uart #(.W_RX(4)) uart (
	.clk(clk), .rst_n(rst_n),
	.hsel(hsel), .haddr(haddr), .hwrite(hwrite), .htrans(htrans), .hready(1'b1),
	.hwdata(hwdata), .hready_resp(hready_resp), .hresp(hresp), .hrdata(hrdata),
	.irq(irq), .tx(line), .rx(line)
);

integer errors = 0;

// The module's lines: an if takes an unknown for false, whatever it tests.
always @ (negedge clk) if (rst_n && ^{line, irq} === 1'bx) begin
	if (errors < 5)
		$display("FAIL: an unknown line, at %0t", $time);
	errors = errors + 1;
end

// The bus: no wait and no error, whatever is asked.
always @ (negedge clk) if (rst_n && {hready_resp, hresp} !== 2'b10) begin
	if (errors < 5)
		$display("FAIL: hready_resp %b, hresp %b, at %0t", hready_resp, hresp, $time);
	errors = errors + 1;
end

// A wait that never ends is a failure, not a bench that hangs.
initial begin
	#1_000_000;
	$display("FAIL: timeout");
	$fatal;
end

task check(input ok, input [8*48-1:0] what);
	if (ok !== 1'b1) begin   // an unknown too
		errors = errors + 1;
		$display("FAIL: %0s", what);
	end
endtask

task wr(input [11:0] a, input [31:0] d);
	begin
		@(negedge clk);
		hsel = 1'b1; haddr = 32'h40070000 | a; hwrite = 1'b1; htrans = 2'b10;
		@(negedge clk);
		hsel = 1'b0; htrans = 2'b00; hwdata = d;
		@(negedge clk);
	end
endtask

reg [31:0] rd_v;
task rd(input [11:0] a);
	begin
		@(negedge clk);
		hsel = 1'b1; haddr = 32'h40070000 | a; hwrite = 1'b0; htrans = 2'b10;
		@(negedge clk);
		hsel = 1'b0; htrans = 2'b00;
		rd_v = hrdata;
		@(negedge clk);
	end
endtask

localparam DR = 12'h000, RSR = 12'h004, FR = 12'h018, IBRD = 12'h024, FBRD = 12'h028,
	LCR_H = 12'h02c, CR = 12'h030, IFLS = 12'h034, IMSC = 12'h038, RIS = 12'h03c,
	MIS = 12'h040, ICR = 12'h044;

// The cycles from a start bit's falling edge to the next byte's.
integer t0, t1, i;
reg prev = 1'b1;
integer edges = 0;
always @ (posedge clk) begin
	if (prev && !line) begin
		edges = edges + 1;
		t0 = t1;
		t1 = $time / 10;
	end
	prev <= line;
end

initial begin
	repeat (3) @(negedge clk);
	rst_n = 1'b1;

	// Reset as the console wants it.
	rd(IBRD); check(rd_v == 6, "IBRD at reset");
	rd(FBRD); check(rd_v == 50, "FBRD at reset");
	rd(CR);   check(rd_v == 32'h301, "CR at reset");
	rd(FR);   check(rd_v == 32'h90, "FR at reset: TXFE, RXFE");

	// Two bytes at 115,200 baud from 12.5 MHz: 108.5 cycles a bit, 1085 a byte. Each has
	// one falling edge, its start bit's.
	wr(DR, 32'hff);
	wr(DR, 32'h80);
	wait (edges == 2);
	check(t1 - t0 >= 1082 && t1 - t0 <= 1088, "a byte's time at IBRD 6, FBRD 50");
	repeat (1200) @(negedge clk);
	rd(FR); check(rd_v[4] == 1'b0 && rd_v[3] == 1'b0, "FR: received, not busy");
	rd(DR); check(rd_v == 32'hff, "first byte back");
	rd(DR); check(rd_v == 32'h80, "second byte back");
	rd(FR); check(rd_v[4], "FR: RXFE once read");

	// Faster for the rest: 16 cycles a bit.
	wr(IBRD, 1); wr(FBRD, 0);
	wr(IFLS, 32'h00);                       // receive at 4, transmit at 4
	wr(ICR, 32'h7ff);
	wr(IMSC, 32'h470);                      // RX, TX, RT, OE

	// Receive: three bytes stay below the trigger level; the timeout takes them, 32
	// bits after the last.
	for (i = 0; i < 3; i = i + 1) wr(DR, 32'h30 + i);
	repeat (3 * 160 + 40) @(negedge clk);
	rd(RIS); check(rd_v[4] == 1'b0 && rd_v[6] == 1'b0, "no RX or RT yet");
	repeat (32 * 16 + 40) @(negedge clk);
	rd(MIS); check(rd_v[6] && irq, "RT 32 bits after the last byte");
	for (i = 0; i < 3; i = i + 1) begin
		rd(DR); check(rd_v == 32'h30 + i, "bytes under RT");
	end
	rd(RIS); check(rd_v[6] == 1'b0, "RT cleared by the FIFO emptied");

	// RT cleared by ICR with a byte left: raised again 32 bits after the read.
	wr(DR, 32'h3a); wr(DR, 32'h3b);
	repeat (2 * 160 + 32 * 16 + 80) @(negedge clk);
	rd(RIS); check(rd_v[6], "RT with two bytes waiting");
	rd(DR); wr(ICR, 32'h40);
	rd(RIS); check(rd_v[6] == 1'b0, "RT cleared by ICR");
	repeat (32 * 16 + 40) @(negedge clk);
	rd(RIS); check(rd_v[6], "RT again 32 bits after the read");
	rd(DR); check(rd_v == 32'h3b, "the byte left");
	wr(ICR, 32'h20);

	// Four bytes reach the receive trigger.
	for (i = 0; i < 4; i = i + 1) wr(DR, 32'h50 + i);
	repeat (4 * 160 + 40) @(negedge clk);
	rd(MIS); check(rd_v[4] && irq, "RX at the trigger level");
	rd(DR);
	rd(RIS); check(rd_v[4] == 1'b0, "RX cleared below the trigger");
	for (i = 1; i < 4; i = i + 1) rd(DR);
	wr(ICR, 32'h7ff);

	// Transmit: ten bytes queued, the interrupt as the FIFO falls to 4; that alone
	// enabled, the bytes coming back raising RX meanwhile.
	wr(IMSC, 32'h20);
	for (i = 0; i < 10; i = i + 1) wr(DR, 32'h60 + i);
	rd(RIS); check(rd_v[5] == 1'b0, "no TX while the FIFO is above 4");
	wait (irq);
	rd(RIS); check(rd_v[5], "TX as the FIFO falls to 4");
	wr(ICR, 32'h20);
	rd(RIS); check(rd_v[5] == 1'b0, "TX cleared by ICR");
	repeat (12 * 160) @(negedge clk);
	for (i = 0; i < 10; i = i + 1) rd(DR);
	wr(ICR, 32'h7ff);
	wr(IMSC, 32'h470);

	// Overrun: 16 bytes fill the receive FIFO of this bench, the 17th is lost.
	wr(IMSC, 32'h400);
	for (i = 0; i < 17; i = i + 1) begin
		rd(FR);
		while (rd_v[5]) rd(FR);
		wr(DR, 32'h70 + i);
	end
	repeat (20 * 160) @(negedge clk);
	rd(FR);  check(rd_v[6], "FR: RXFF");
	rd(MIS); check(rd_v[10] && irq, "OE on the byte past a full FIFO");
	rd(RSR); check(rd_v[3], "RSR: OE");
	wr(RSR, 0);
	rd(RSR); check(rd_v[3] == 1'b0, "RSR cleared by a write");
	for (i = 0; i < 16; i = i + 1) begin
		rd(DR); check(rd_v == 32'h70 + i, "the 16 bytes kept, in order");
	end
	wr(ICR, 32'h400);
	check(!irq, "irq low once all cleared");

	// The transmit FIFO, its transmitter off: full at 32 bytes and not at 31, the 33rd
	// lost; not full once a byte leaves. The bytes come back in order.
	wr(CR, 32'h201);
	for (i = 0; i < 31; i = i + 1) wr(DR, 32'h80 + i);
	rd(FR); check(rd_v[5] == 1'b0 && rd_v[7] == 1'b0, "FR: neither TXFF nor TXFE at 31 bytes");
	wr(DR, 32'h9f);
	rd(FR); check(rd_v[5] && !rd_v[7], "FR: TXFF at 32 bytes");
	wr(DR, 32'hee);
	rd(FR); check(rd_v[5], "FR: TXFF still, a byte written in vain");
	wr(CR, 32'h301);
	repeat (40) @(negedge clk);
	rd(FR); check(rd_v[5] == 1'b0, "FR: TXFF gone with the first byte sent");
	for (i = 0; i < 32; i = i + 1) begin
		rd(FR);
		while (rd_v[4]) rd(FR);
		rd(DR); check(rd_v == 32'h80 + i, "the 32 bytes sent, in order");
	end
	repeat (400) @(negedge clk);
	rd(FR); check(rd_v[4] && rd_v[7] && !rd_v[3], "and no 33rd");
	wr(ICR, 32'h7ff);

	// Without FIFOs: one byte each way; the first goes straight to the shifter, the
	// second fills the holding register.
	wr(LCR_H, 32'h60);
	wr(DR, 32'h11);
	wr(DR, 32'h12);
	rd(FR); check(rd_v[5], "TXFF with one byte waiting, FIFOs off");
	repeat (200) @(negedge clk);
	rd(FR); check(rd_v[6], "RXFF with one byte, FIFOs off");
	rd(DR); check(rd_v == 32'h11, "byte back, FIFOs off");
	repeat (200) @(negedge clk);
	rd(DR); check(rd_v == 32'h12, "second byte back, FIFOs off");

	// Disabled: nothing goes out.
	wr(CR, 32'h300);
	wr(DR, 32'h22);
	repeat (400) @(negedge clk);
	rd(FR); check(rd_v[5] && rd_v[4], "UARTEN off: the byte waits");

	if (errors == 0)
		$display("ok");
	else begin
		$display("FAIL: %0d errors", errors);
		$fatal;
	end
	$finish(0);
end

endmodule
