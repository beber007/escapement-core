// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// soc_sram against a model: four masters, the instruction and data ports of two cores,
// issue random transfers over the first 64 bytes, so that the two cores often write one
// stripe at once and read the words the other writes. A write lands at the end of its
// data phase, once its HREADY is high; a read returns the memory as it stands at the end
// of its address phase, the writes landing then included. Every read is checked; the
// clashes and the reads that needed the bypass are counted, both must occur. A write
// waits one cycle at most: the core that waited wins the next clash.
//
//   iverilog -g2005 -o tb_sram fpga/test/tb_sram.v fpga/soc_sram.v && vvp tb_sram
//
// Prints "ok" or the first difference, and exits 1 on one. +cycles=N, 200000 by default.

`timescale 1ns/1ps
`default_nettype none

module tb_sram;

reg clk = 0, rst_n = 0;
always #5 clk = !clk;

reg  [31:0] i0_haddr = 0, i1_haddr = 0, d0_haddr = 0, d1_haddr = 0;
reg  [1:0]  i0_htrans = 0, i1_htrans = 0, d0_htrans = 0, d1_htrans = 0;
reg         d0_hwrite = 0, d1_hwrite = 0;
reg  [2:0]  d0_hsize = 2, d1_hsize = 2;
reg  [31:0] d0_hwdata = 0, d1_hwdata = 0;
wire [31:0] i0_hrdata, i1_hrdata, d0_hrdata, d1_hrdata;
wire        d0_hready, d1_hready;

soc_sram #(.W_WORDS(14)) dut (
	.clk (clk), .rst_n (rst_n), .live1 (1'b1),
	.i0_haddr (i0_haddr), .i0_htrans (i0_htrans), .i0_hready (1'b1), .i0_hrdata (i0_hrdata),
	.i1_haddr (i1_haddr), .i1_htrans (i1_htrans), .i1_hready (1'b1), .i1_hrdata (i1_hrdata),
	.d0_haddr (d0_haddr), .d0_hwrite (d0_hwrite), .d0_htrans (d0_htrans),
	.d0_hsize (d0_hsize), .d0_hready (d0_hready), .d0_hready_resp (d0_hready),
	.d0_hwdata (d0_hwdata), .d0_hrdata (d0_hrdata),
	.d1_haddr (d1_haddr), .d1_hwrite (d1_hwrite), .d1_htrans (d1_htrans),
	.d1_hsize (d1_hsize), .d1_hready (d1_hready), .d1_hready_resp (d1_hready),
	.d1_hwdata (d1_hwdata), .d1_hrdata (d1_hrdata)
);

// The model: 16 words, all the masters reach.
reg [31:0] mem [0:15];

// Each data port's transfer in its data phase.
reg        dp_valid [0:1];
reg        dp_write [0:1];
reg [3:0]  dp_word  [0:1];
reg [3:0]  dp_bytes [0:1];
// Each port's read in its data phase, and the value it must return: I0, D0, I1, D1.
reg        rd_valid [0:3];
reg [31:0] rd_want  [0:3];
reg        rd_hit   [0:3];   // a write landed on its word in its address phase

integer cycles, n, k, b, errors, clashes, bypasses, reads;

// The module's lines: an if takes an unknown for false, whatever it tests.
always @ (negedge clk) if (rst_n && ^{d0_hready, d1_hready} === 1'bx) begin
	if (errors < 5)
		$display("FAIL: an unknown line, at %0t", $time);
	errors = errors + 1;
end

reg [31:0] next [0:15];
reg [31:0] seed;

function [3:0] bytes_of(input [2:0] size, input [1:0] a);
	bytes_of = size == 0 ? 4'b0001 << a : size == 1 ? 4'b0011 << {a[1], 1'b0} : 4'b1111;
endfunction

function [31:0] rnd(input integer dummy);
begin
	seed = seed * 32'd1664525 + 32'd1013904223;
	rnd = seed;
end
endfunction

task new_transfer(input integer c);
	reg [31:0] r;
	reg [2:0]  size;
	reg [31:0] a;
begin
	r = rnd(0);
	size = r[1:0] == 0 ? 0 : r[1:0] == 1 ? 1 : 2;
	a = {26'h0, r[7:4], 2'b00};
	if (size == 0) a[1:0] = r[9:8];
	if (size == 1) a[1] = r[8];
	if (c == 0) begin
		d0_htrans = r[12:10] == 0 ? 2'b00 : 2'b10;
		d0_hwrite = r[13];
		d0_hsize = size;
		d0_haddr = a;
	end else begin
		d1_htrans = r[12:10] == 0 ? 2'b00 : 2'b10;
		d1_hwrite = r[13];
		d1_hsize = size;
		d1_haddr = a;
	end
end
endtask

reg        wait0, wait1, waited0 = 0, waited1 = 0;
reg [31:0] got [0:3];

initial begin
	if (!$value$plusargs("cycles=%d", cycles)) cycles = 200000;
	seed = 32'h12345678;
	errors = 0; clashes = 0; bypasses = 0; reads = 0;
	for (n = 0; n < 16; n = n + 1) mem[n] = 0;
	for (n = 0; n < 2; n = n + 1) dp_valid[n] = 0;
	for (n = 0; n < 4; n = n + 1) rd_valid[n] = 0;
	// The SRAM is not reset: write the 16 words first, from core 0, one a cycle.
	repeat (2) @(posedge clk);
	rst_n = 1;
	for (n = 0; n <= 16; n = n + 1) begin
		@(negedge clk);
		d0_hwdata = 0;
		if (n < 16) begin
			d0_htrans = 2'b10; d0_hwrite = 1; d0_hsize = 2; d0_haddr = 4 * n;
		end else begin
			d0_htrans = 0;
		end
	end
	@(negedge clk);
	for (k = 0; k < cycles; k = k + 1) begin
		// Between the edges: the data phases' outputs, then the next address phases.
		@(negedge clk);
		got[0] = i0_hrdata; got[1] = d0_hrdata; got[2] = i1_hrdata; got[3] = d1_hrdata;
		for (n = 0; n < 4; n = n + 1)
			if (rd_valid[n] && got[n] !== rd_want[n] &&
			    !(n == 1 && !d0_hready) && !(n == 3 && !d1_hready)) begin
				if (errors < 5)
					$display("cycle %0d: port %0d read %h, want %h", k, n, got[n],
					         rd_want[n]);
				errors = errors + 1;
			end
		wait0 = !d0_hready;
		wait1 = !d1_hready;
		if (wait0 || wait1) clashes = clashes + 1;
		if (wait0 && waited0 || wait1 && waited1) begin
			if (errors < 5)
				$display("cycle %0d: a write waits a second cycle", k);
			errors = errors + 1;
		end
		waited0 = wait0;
		waited1 = wait1;
		// Next address phases, for the ports that take one.
		i0_haddr = {26'h0, rnd(0) >> 28, 2'b00}; i0_htrans = 2'b10;
		i1_haddr = {26'h0, rnd(0) >> 28, 2'b00}; i1_htrans = 2'b10;
		if (!wait0) new_transfer(0);
		if (!wait1) new_transfer(1);
		// The model's state after this edge: the writes landing now.
		for (n = 0; n < 16; n = n + 1) next[n] = mem[n];
		for (n = 0; n < 2; n = n + 1)
			if (dp_valid[n] && dp_write[n] && !(n == 0 ? wait0 : wait1))
				for (b = 0; b < 4; b = b + 1)
					if (dp_bytes[n][b])
						next[dp_word[n]][8 * b +: 8] =
							(n == 0 ? d0_hwdata : d1_hwdata) >> (8 * b);
		// The reads whose address phase is taken now return next.
		rd_valid[0] = 1; rd_want[0] = next[i0_haddr[5:2]];
		rd_valid[2] = 1; rd_want[2] = next[i1_haddr[5:2]];
		rd_hit[0] = next[i0_haddr[5:2]] !== mem[i0_haddr[5:2]];
		rd_hit[2] = next[i1_haddr[5:2]] !== mem[i1_haddr[5:2]];
		if (!wait0) begin
			rd_valid[1] = d0_htrans[1] && !d0_hwrite;
			rd_want[1] = next[d0_haddr[5:2]];
			rd_hit[1] = next[d0_haddr[5:2]] !== mem[d0_haddr[5:2]];
		end
		if (!wait1) begin
			rd_valid[3] = d1_htrans[1] && !d1_hwrite;
			rd_want[3] = next[d1_haddr[5:2]];
			rd_hit[3] = next[d1_haddr[5:2]] !== mem[d1_haddr[5:2]];
		end
		for (n = 0; n < 4; n = n + 1)
			if (rd_valid[n]) begin
				reads = reads + 1;
				if (rd_hit[n]) bypasses = bypasses + 1;
			end
		for (n = 0; n < 16; n = n + 1) mem[n] = next[n];
		if (!wait0) begin
			dp_valid[0] = d0_htrans[1]; dp_write[0] = d0_hwrite;
			dp_word[0] = d0_haddr[5:2]; dp_bytes[0] = bytes_of(d0_hsize, d0_haddr[1:0]);
		end
		if (!wait1) begin
			dp_valid[1] = d1_htrans[1]; dp_write[1] = d1_hwrite;
			dp_word[1] = d1_haddr[5:2]; dp_bytes[1] = bytes_of(d1_hsize, d1_haddr[1:0]);
		end
		// The data of the writes entering their data phase, set after the edge.
		@(posedge clk);
		#1;
		if (dp_valid[0] && dp_write[0] && !wait0) d0_hwdata = rnd(0);
		if (dp_valid[1] && dp_write[1] && !wait1) d1_hwdata = rnd(0);
	end
	$display("%0d cycles, %0d reads, %0d through the bypass, %0d cycles with a wait",
	         cycles, reads, bypasses, clashes);
	if (errors == 0 && clashes > 0 && bypasses > 0)
		$display("ok");
	else begin
		$display("FAIL: %0d errors", errors);
		$finish(1);
	end
	$finish(0);
end

endmodule

`default_nettype wire
