// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// soc_sdram with the model of the board's SDRAM (sdr_sdram.v), its clock inverted as
// top.v gives it: a core's reads and writes of bytes, halfwords and words at random,
// back to back or apart, on 256 words spread over the 32 MiB (every row, bank and
// column bit set or clear among them, and 32 runs of 4 words, some across two lines),
// a quarter of the time the word just used again, with pauses of up to 15 cycles, so
// that the cache hits, misses, evicts, and reads a word written the cycle before. Half
// the words are written first; the others hold what the SDRAM held at reset, as the
// model is loaded with it, and none is in the cache. For +cycles=N cycles after the
// init (100000 by default, some 14 refreshes); each read must return what was last
// written there. The
// model counts any breach of the SDRAM's timings. Prints the cycles of a read's and a
// write's data phase, then "ok", or the first differences, and exits 1 on one.
//
//   iverilog -g2005 -o tb_sdram fpga/test/tb_sdram.v fpga/test/sdr_sdram.v fpga/soc_sdram.v
//   vvp tb_sdram

`timescale 1ns/1ps
`default_nettype none

module tb_sdram;

reg clk = 0, rst_n = 0;
always #26.667 clk = !clk;   // 18.75 MHz

reg  [31:0] haddr = 0, hwdata = 0;
reg         hsel = 0, hwrite = 0;
reg  [2:0]  hsize = 0;
reg  [1:0]  htrans = 0;
wire        hready, hresp;
wire [31:0] hrdata;
wire        cke, csn, rasn, casn, wen, dq_oe;
wire [1:0]  ba, dqm;
wire [12:0] a;
wire [15:0] dq_o, dq;

soc_sdram dut (
	.clk (clk), .rst_n (rst_n),
	.hsel (hsel), .haddr (haddr), .hwrite (hwrite), .hsize (hsize), .htrans (htrans),
	.hready (hready), .hwdata (hwdata), .hready_resp (hready), .hresp (hresp),
	.hrdata (hrdata),
	.sd_cke (cke), .sd_csn (csn), .sd_rasn (rasn), .sd_casn (casn), .sd_wen (wen),
	.sd_ba (ba), .sd_a (a), .sd_dqm (dqm), .sd_dq_o (dq_o), .sd_dq_oe (dq_oe),
	.sd_dq_i (dq)
);

// The pins' delays, a few ns each way.
wire #3 sd_clk = !clk;
wire [3:0]  #4 cmd_d = {csn, rasn, casn, wen};
wire [1:0]  #4 ba_d = ba, dqm_d = dqm;
wire [12:0] #4 a_d = a;
wire        #4 cke_d = cke;
assign #4 dq = dq_oe ? dq_o : 16'hzzzz;

sdr_sdram sdram (
	.clk (sd_clk), .cke (cke_d), .csn (cmd_d[3]), .rasn (cmd_d[2]), .casn (cmd_d[1]),
	.wen (cmd_d[0]), .ba (ba_d), .a (a_d), .dqm (dqm_d), .dq (dq)
);

reg [31:0] spot [0:255];   // the words' addresses
reg [31:0] want [0:255];
integer errors = 0, k, n, cycles, i;
integer rd_n = 0, rd_cycles = 0, wr_n = 0, wr_cycles = 0, phase = 0, nt = 0;
integer hits = 0, pause = 0, script = 0;

// The module's lines: an if takes an unknown for false, whatever it tests.
always @ (negedge clk) if (rst_n && ^{hready, cke, csn, rasn, casn, wen, ba,
                                   a, dqm, dq_oe} === 1'bx) begin
	if (errors < 5)
		$display("FAIL: an unknown line, at %0t", $time);
	errors = errors + 1;
end

// No access ends in an error.
always @ (negedge clk) if (rst_n && hresp !== 1'b0) begin
	if (errors < 5)
		$display("FAIL: hresp %b, at %0t", hresp, $time);
	errors = errors + 1;
end

reg [7:0]  sspot;
reg [31:0] seed, r, m, want_data;
reg        d_rd, d_wr;
reg [7:0]  d_spot;
reg [1:0]  d_byte;
reg [2:0]  d_size;

function [31:0] rnd(input integer dummy);
begin
	seed = seed * 32'd1664525 + 32'd1013904223;
	rnd = seed;
end
endfunction

function [31:0] lanes(input [2:0] size, input [1:0] b);
	lanes = size == 3'd0 ? 32'hff << (8 * b) : size == 3'd1 ? 32'hffff << (16 * b[1]) :
	        32'hffffffff;
endfunction

initial begin
	if (!$value$plusargs("cycles=%d", cycles)) cycles = 100000;
	seed = 32'h2468ace1;
	for (i = 0; i < 256; i = i + 1) begin
		r = rnd(0);
		// The first 23 spots one address bit each from 0x12000000, offset 0 to soc_sdram,
		// tag 0, which a cleared line holds; then at random; then runs of 4.
		spot[i] = i < 23 ? 32'h12000000 ^ (32'h4 << i) :
		          i < 128 || i % 4 == 0 ? 32'h11000000 | (r & 32'h01fffffc) : spot[i - 1] + 4;
	end
	// What the SDRAM holds at reset, at each word: {bank, row, column} as soc_sdram maps
	// an address.
	for (i = 0; i < 256; i = i + 1) begin
		r = rnd(0);
		sdram.mem[{spot[i][11:10], spot[i][24:12], spot[i][9:2], 1'b0}] = r[15:0];
		sdram.mem[{spot[i][11:10], spot[i][24:12], spot[i][9:2], 1'b1}] = r[31:16];
	end
	for (i = 0; i < 256; i = i + 1)
		want[i] = {sdram.mem[{spot[i][11:10], spot[i][24:12], spot[i][9:2], 1'b1}],
		           sdram.mem[{spot[i][11:10], spot[i][24:12], spot[i][9:2], 1'b0}]};
	repeat (3) @(posedge clk);
	rst_n = 1;
	// The even words written first, whole; the init holds the first.
	d_rd = 0; d_wr = 0;
	for (k = 0; k < cycles || nt <= 128 && k < 2 * cycles; k = k + 1) begin
		@(negedge clk);
		if (hready) begin
			if (d_rd) begin
				m = lanes(d_size, d_byte);
				if ((hrdata & m) !== (want[d_spot] & m)) begin
					if (errors < 10)
						$display("cycle %0d: read %h at %h, want %h", k, hrdata & m,
						         spot[d_spot], want[d_spot] & m);
					errors = errors + 1;
				end
				rd_n = rd_n + 1; rd_cycles = rd_cycles + phase;
				if (phase == 1)
					hits = hits + 1;
			end
			if (d_wr) begin
				m = lanes(d_size, d_byte);
				want[d_spot] = want[d_spot] & ~m | want_data & m;
				wr_n = wr_n + 1; wr_cycles = wr_cycles + phase;
			end
			phase = 1;
			r = rnd(0);
			d_spot = nt < 128 ? 2 * nt : r[23:22] == 0 ? d_spot : r[15:8];
			if (pause > 0) begin
				pause = pause - 1;
				d_wr = 0; d_rd = 0;
			end else if (script == 2) begin
				// A read, a pause for its fill, a write that hits with the SDRAM free and
				// so ends in one cycle, then a read of the word at once.
				d_spot = sspot; d_wr = 1; d_rd = 0; script = 1;
			end else if (script == 1) begin
				d_spot = sspot; d_wr = 0; d_rd = 1; script = 0;
			end else begin
				d_wr = nt < 128 || r[2:0] < 3;
				d_rd = !d_wr && r[2:0] != 7;
				if (r[2:0] == 7)
					pause = r[27:24];
				if (nt >= 128 && d_rd && r[31:29] == 0) begin
					script = 2; sspot = d_spot; pause = 12;
				end
			end
			d_size = nt < 128 ? 3'd2 : r[17:16] % 3;
			if (d_rd || d_wr)
				nt = nt + 1;
			d_byte = d_size == 2 ? 2'd0 : d_size == 1 ? {r[18], 1'b0} : r[19:18];
			hsel = d_rd || d_wr; htrans = hsel ? 2'b10 : 2'b00; hwrite = d_wr;
			hsize = d_size; haddr = spot[d_spot] | d_byte;
		end else
			phase = phase + 1;
		@(posedge clk);
		#1;
		// The data in the data phase's first cycle only: soc_sdram must take it then, as
		// a core reset in a later one would give 0.
		if (d_wr && phase == 1) begin
			hwdata = rnd(0);
			want_data = hwdata;
		end else
			hwdata = 32'hxxxxxxxx;
	end
	@(negedge clk);
	hsel = 0; htrans = 0;
	repeat (20) @(negedge clk);
	errors = errors + sdram.errors;
	$display("%0d reads, %0d hits, %0d.%02d cycles each; %0d writes, %0d.%02d cycles each",
	         rd_n, hits, rd_cycles / rd_n, rd_cycles * 100 / rd_n % 100,
	         wr_n, wr_cycles / wr_n, wr_cycles * 100 / wr_n % 100);
	if (rd_n < 1000) begin
		$display("only %0d reads", rd_n);
		errors = errors + 1;
	end
	if (errors == 0)
		$display("ok");
	else begin
		$display("FAIL: %0d errors", errors);
		$fatal;
	end
	$finish(0);
end

endmodule

`default_nettype wire
