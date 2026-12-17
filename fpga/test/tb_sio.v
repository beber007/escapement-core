// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// soc_sio's two ports: CPUID, the FIFOs between the cores and their flags, the GPIO and
// its inputs, and RISCV_SOFTIRQ written by both cores in one cycle; then each core
// streams words to the other through its FIFO for +cycles=N cycles (100000 by
// default), polling FIFO_ST as Escapement's port does, every word checked in order.
//
//   iverilog -g2005 -o tb_sio fpga/test/tb_sio.v fpga/soc_sio.v && vvp tb_sio
//
// Prints "ok" or the first differences, and exits 1 on one.

`timescale 1ns/1ps
`default_nettype none

module tb_sio;

reg clk = 0, rst_n = 0;
always #5 clk = !clk;

reg  [31:0] haddr0 = 0, haddr1 = 0, hwdata0 = 0, hwdata1 = 0;
reg         hsel0 = 0, hsel1 = 0, hwrite0 = 0, hwrite1 = 0;
reg  [1:0]  htrans0 = 0, htrans1 = 0;
wire [31:0] hrdata0, hrdata1, gpio;
wire [1:0]  soft_irq;
reg  [31:0] pins = 0;

soc_sio dut (
	.clk (clk), .rst_n (rst_n),
	.hsel0 (hsel0), .haddr0 (haddr0), .hwrite0 (hwrite0), .htrans0 (htrans0),
	.hready0 (1'b1), .hwdata0 (hwdata0), .hrdata0 (hrdata0),
	.hsel1 (hsel1), .haddr1 (haddr1), .hwrite1 (hwrite1), .htrans1 (htrans1),
	.hready1 (1'b1), .hwdata1 (hwdata1), .hrdata1 (hrdata1),
	.pins (pins | gpio), .pins_in (), .gpio (gpio), .soft_irq (soft_irq)
);

integer errors = 0;

task check(input [255:0] what, input [31:0] got, input [31:0] want);
	if (got !== want) begin
		if (errors < 10)
			$display("%0s: %h, want %h", what, got, want);
		errors = errors + 1;
	end
endtask

// One cycle: an address phase on each port (or none), then its data phase, in which
// the write data goes and the read data comes. r0 and r1 return what was read. A write
// takes effect at the end of its data phase: the outputs are checked an edge later.
reg [31:0] r0, r1;
task both(input t0, input w0, input [11:0] a0, input [31:0] d0,
          input t1, input w1, input [11:0] a1, input [31:0] d1);
begin
	@(negedge clk);
	hsel0 = t0; htrans0 = t0 ? 2'b10 : 2'b00; hwrite0 = w0; haddr0 = {20'hd0000, a0};
	hsel1 = t1; htrans1 = t1 ? 2'b10 : 2'b00; hwrite1 = w1; haddr1 = {20'hd0000, a1};
	@(negedge clk);
	hsel0 = 0; htrans0 = 0; hsel1 = 0; htrans1 = 0;
	hwdata0 = d0; hwdata1 = d1;
	r0 = hrdata0; r1 = hrdata1;
end
endtask

task rd0(input [11:0] a); both(1, 0, a, 0, 0, 0, 0, 0); endtask
task rd1(input [11:0] a); both(0, 0, 0, 0, 1, 0, a, 0); endtask
task wr0(input [11:0] a, input [31:0] d); both(1, 1, a, d, 0, 0, 0, 0); endtask
task wr1(input [11:0] a, input [31:0] d); both(0, 0, 0, 0, 1, 1, a, d); endtask

integer k, n, cycles;
reg [31:0] seed;
reg [31:0] sent [0:1], recv [0:1];
reg        busy;

function [31:0] rnd(input integer dummy);
begin
	seed = seed * 32'd1664525 + 32'd1013904223;
	rnd = seed;
end
endfunction

initial begin
	if (!$value$plusargs("cycles=%d", cycles)) cycles = 100000;
	seed = 32'h2468ace1;
	repeat (2) @(posedge clk);
	rst_n = 1;

	rd0(12'h000); check("CPUID of core 0", r0, 0);
	rd1(12'h000); check("CPUID of core 1", r1, 1);
	rd0(12'h050); check("FIFO_ST of core 0 at reset", r0, 32'h2);

	// Core 0 fills its FIFO: four words go, the fifth sets WOF.
	for (n = 0; n < 5; n = n + 1)
		wr0(12'h054, 32'h100 + n);
	rd0(12'h050); check("FIFO_ST of core 0, full", r0, 32'h4);
	rd1(12'h050); check("FIFO_ST of core 1, a word", r1, 32'h3);
	for (n = 0; n < 4; n = n + 1) begin
		rd1(12'h058); check("core 1 pops", r1, 32'h100 + n);
	end
	rd1(12'h050); check("FIFO_ST of core 1, empty", r1, 32'h2);
	rd1(12'h058); check("core 1 pops an empty FIFO", r1, 0);
	rd1(12'h050); check("FIFO_ST of core 1, ROE", r1, 32'ha);
	wr1(12'h050, 0);
	rd1(12'h050); check("FIFO_ST of core 1, cleared", r1, 32'h2);
	rd0(12'h050); check("FIFO_ST of core 0, WOF", r0, 32'h6);
	wr0(12'h050, 0);
	rd0(12'h050); check("FIFO_ST of core 0, cleared", r0, 32'h2);

	// Both push and pop in one cycle.
	both(1, 1, 12'h054, 32'haa, 1, 1, 12'h054, 32'hbb);
	both(1, 0, 12'h058, 0, 1, 0, 12'h058, 0);
	check("core 0 pops core 1's", r0, 32'hbb);
	check("core 1 pops core 0's", r1, 32'haa);

	// The GPIO: core 0's write applies first, then core 1's.
	wr0(12'h030, 32'hffffffff);
	both(1, 1, 12'h010, 32'h0000ffff, 1, 1, 12'h018, 32'h00ff0000);   // OUT, OUT_SET
	rd0(12'h010); check("GPIO_OUT, written then set", r0, 32'h00ffffff);
	both(1, 1, 12'h018, 32'hf0000000, 1, 1, 12'h020, 32'hf0000001);   // SET, CLR
	rd1(12'h010); check("GPIO_OUT, set then cleared", r1, 32'h00fffffe);
	both(1, 1, 12'h028, 32'h1, 1, 1, 12'h028, 32'h3);                 // XOR, XOR
	rd0(12'h010); check("GPIO_OUT, two XORs", r0, 32'h00fffffc);
	@(posedge clk); #1;
	check("gpio", gpio, 32'h00fffffc);
	wr1(12'h040, 32'h0000ff00);                                       // OE_CLR
	@(posedge clk); #1;
	check("gpio, OE cleared", gpio, 32'h00ff00fc);

	// GPIO_IN: the pads, here the pins ORed with gpio as soc.v does, two registers late.
	@(posedge clk); @(posedge clk);
	rd0(12'h004); check("GPIO_IN, the pins driven", r0, 32'h00ff00fc);
	@(negedge clk); pins = 32'h80000a00;
	@(posedge clk); #1;
	check("GPIO_IN, an edge after", dut.pins_in, 32'h00ff00fc);
	@(posedge clk); #1;
	check("GPIO_IN, two edges after", dut.pins_in, 32'h80ff0afc);
	rd1(12'h004); check("GPIO_IN, read by core 1", r1, 32'h80ff0afc);
	@(negedge clk); pins = 0;

	// RISCV_SOFTIRQ: core 0 sets core 1's, core 1 clears it in the same cycle.
	both(1, 1, 12'h1a0, 32'h2, 1, 1, 12'h1a0, 32'h200);
	@(posedge clk); #1;
	check("soft_irq, set then cleared", soft_irq, 2'b00);
	both(1, 1, 12'h1a0, 32'h1, 0, 0, 0, 0);
	@(posedge clk); #1;
	check("soft_irq of core 0", soft_irq, 2'b01);
	rd1(12'h1a0); check("RISCV_SOFTIRQ read", r1, 32'h101);
	wr0(12'h1a0, 32'h100);
	@(posedge clk); #1;
	check("soft_irq cleared", soft_irq, 2'b00);

	// Streaming: each core sends the next word when its FIFO_ST says RDY, takes one
	// when it says VLD, at random moments; every word arrives once and in order.
	sent[0] = 0; sent[1] = 0; recv[0] = 0; recv[1] = 0;
	for (k = 0; k < cycles; k = k + 1) begin
		rd0(12'h050); r1 = 0;
		n = rnd(0);
		if (n[0] && r0[1]) begin
			wr0(12'h054, 32'h10000000 + sent[0]);
			sent[0] = sent[0] + 1;
		end
		if (n[1] && r0[0]) begin
			rd0(12'h058);
			check("core 0 receives", r0, 32'h20000000 + recv[0]);
			recv[0] = recv[0] + 1;
		end
		rd1(12'h050);
		if (n[2] && r1[1]) begin
			wr1(12'h054, 32'h20000000 + sent[1]);
			sent[1] = sent[1] + 1;
		end
		if (n[3] && r1[0]) begin
			rd1(12'h058);
			check("core 1 receives", r1, 32'h10000000 + recv[1]);
			recv[1] = recv[1] + 1;
		end
	end
	rd0(12'h050); check("no flag set by the stream, core 0", r0 & 32'hc, 0);
	rd1(12'h050); check("no flag set by the stream, core 1", r1 & 32'hc, 0);
	$display("%0d and %0d words sent, %0d and %0d received", sent[0], sent[1], recv[1],
	         recv[0]);
	if (errors == 0 && recv[0] > 1000 && recv[1] > 1000)
		$display("ok");
	else begin
		$display("FAIL: %0d errors", errors);
		$finish(1);
	end
	$finish(0);
end

endmodule

`default_nettype wire
