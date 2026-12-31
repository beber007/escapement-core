// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// soc_arbiter between two cores and a peripheral of 16 registers: each core reads and
// writes its own eight at random, every cycle it may, for +cycles=N cycles (200000 by
// default), and each read must return the core's last write there, of the size it was
// written with. The cycles a core waited are counted, and must occur. In the first half
// the peripheral never waits, and no core waits two cycles in a row; in the second it
// waits 0 to 3 cycles in each data phase, at random, as the memory bus's slaves do, and
// now and then the cores are reset while it waits on a read: the transfers both then
// start must each go out, though the read's data phase is no core's any more. The
// peripheral's hresp, a cycle in four at random, goes to the core whose data phase it is,
// and to it alone.
//
//   iverilog -g2005 -o tb_arbiter fpga/test/tb_arbiter.v fpga/soc_arbiter.v
//   vvp tb_arbiter
//
// Prints "ok" or the first differences, and exits 1 on one.

`timescale 1ns/1ps
`default_nettype none

module tb_arbiter;

reg clk = 0, rst_n = 0;
always #5 clk = !clk;

reg  [31:0] haddr0 = 0, haddr1 = 0, hwdata0 = 0, hwdata1 = 0;
reg         hwrite0 = 0, hwrite1 = 0;
reg  [2:0]  hsize0 = 0, hsize1 = 0;
reg  [1:0]  htrans0 = 0, htrans1 = 0;
wire        hready0, hready1, hresp0, hresp1;
wire [31:0] hrdata0, hrdata1;
wire [31:0] m_haddr, m_hwdata;
wire        m_hwrite, m_hready;
wire [2:0]  m_hsize;
wire        p_ready;
reg         p_resp = 0;
wire [1:0]  m_htrans;
reg  [31:0] p_hrdata;

soc_arbiter dut (
	.clk (clk), .rst_n (rst_n), .live1 (1'b1),
	.hsel0 (1'b1), .haddr0 (haddr0), .hwrite0 (hwrite0), .hsize0 (hsize0), .htrans0 (htrans0),
	.hready0 (hready0), .hwdata0 (hwdata0), .hready_resp0 (hready0), .hresp0 (hresp0),
	.hrdata0 (hrdata0),
	.hsel1 (1'b1), .haddr1 (haddr1), .hwrite1 (hwrite1), .hsize1 (hsize1), .htrans1 (htrans1),
	.hready1 (hready1), .hwdata1 (hwdata1), .hready_resp1 (hready1), .hresp1 (hresp1),
	.hrdata1 (hrdata1),
	.m_haddr (m_haddr), .m_hwrite (m_hwrite), .m_hsize (m_hsize), .m_htrans (m_htrans), .m_hready (m_hready),
	.m_hwdata (m_hwdata), .m_hready_resp (p_ready), .m_hresp (p_resp), .m_hrdata (p_hrdata)
);

// The peripheral: 16 registers, as soc_chip's blocks, each with the size of its last
// write in its top bits, which the writes leave 0.
reg [31:0] regs [0:15];
reg        p_valid, p_write, slow;
reg [3:0]  p_reg;
reg [2:0]  p_size;
reg [1:0]  p_wait;
assign p_ready = !(p_valid && p_wait != 0);
always @ (posedge clk) begin
	p_resp <= $random % 4 == 0;
	if (m_hready) begin
		if (p_valid && p_write)
			regs[p_reg] <= m_hwdata | {p_size, 29'h0};
		p_valid <= m_htrans[1];
		p_write <= m_hwrite;
		p_reg <= m_haddr[5:2];
		p_size <= m_hsize;
		p_wait <= slow && m_htrans[1] ? $random : 2'd0;
	end else
		p_wait <= p_wait - 2'd1;
end
always @ (*)
	p_hrdata = p_valid && !p_write && p_ready ? regs[p_reg] : 32'h0;

// Each core's last write to each of its registers, and its read in its data phase.
reg [31:0] want [0:15];
reg        rd [0:1];
reg [3:0]  rd_reg [0:1];
reg        wr [0:1];
reg [3:0]  wr_reg [0:1];
reg [2:0]  wr_size [0:1];
reg        waited [0:1];

integer k, n, cycles, errors, waits, resets, resps0 = 0, resps1 = 0;

// The module's lines: an if takes an unknown for false, whatever it tests.
always @ (negedge clk) if (rst_n && ^{hready0, hready1, hresp0, hresp1, m_htrans,
                                   m_hwrite, m_hready} === 1'bx) begin
	if (errors < 5)
		$display("FAIL: an unknown line, at %0t", $time);
	errors = errors + 1;
end

reg [31:0] seed, r;

function [31:0] rnd(input integer dummy);
begin
	seed = seed * 32'd1664525 + 32'd1013904223;
	rnd = seed;
end
endfunction

initial begin
	if (!$value$plusargs("cycles=%d", cycles)) cycles = 200000;
	slow = 0;
	seed = 32'h13579bdf;
	errors = 0; waits = 0; resets = 0;
	p_valid = 0;
	for (n = 0; n < 16; n = n + 1) begin
		regs[n] = 0;
		want[n] = 0;
	end
	for (n = 0; n < 2; n = n + 1) begin
		rd[n] = 0; wr[n] = 0; waited[n] = 0;
	end
	repeat (2) @(posedge clk);
	rst_n = 1;
	for (k = 0; k < cycles; k = k + 1) begin
		@(negedge clk);
		if (k == cycles / 2)
			slow = 1;
		// The cores reset while the peripheral waits on a read: their transfers dropped.
		if (slow && p_valid && !p_write && p_wait >= 2 && rnd(0) % 16 == 0) begin
			rst_n = 0;
			htrans0 = 0; htrans1 = 0;
			for (n = 0; n < 2; n = n + 1) begin
				rd[n] = 0; wr[n] = 0; waited[n] = 0;
			end
			@(posedge clk);
			#1 rst_n = 1;
			resets = resets + 1;
			@(negedge clk);
		end
		// The peripheral's response: core 0 has its registers 0 to 7, core 1 the others.
		if ({hresp1, hresp0} !== {(rd[1] || wr[1]) && p_valid && p_reg[3] && p_resp,
		                          (rd[0] || wr[0]) && p_valid && !p_reg[3] && p_resp}) begin
			if (errors < 5)
				$display("cycle %0d: hresp %b and %b, the peripheral's %b", k, hresp0, hresp1,
				         p_resp);
			errors = errors + 1;
		end
		if (hresp0) resps0 = resps0 + 1;
		if (hresp1) resps1 = resps1 + 1;
		// The data phases: reads checked, and new address phases where the core takes
		// one.
		if (hready0) begin
			if (rd[0] && hrdata0 !== want[rd_reg[0]]) begin
				if (errors < 5)
					$display("cycle %0d: core 0 read %h at %0d, want %h", k, hrdata0,
					         rd_reg[0], want[rd_reg[0]]);
				errors = errors + 1;
			end
			if (wr[0]) want[wr_reg[0]] = hwdata0 | {wr_size[0], 29'h0};
		end
		if (hready1) begin
			if (rd[1] && hrdata1 !== want[rd_reg[1]]) begin
				if (errors < 5)
					$display("cycle %0d: core 1 read %h at %0d, want %h", k, hrdata1,
					         rd_reg[1], want[rd_reg[1]]);
				errors = errors + 1;
			end
			if (wr[1]) want[wr_reg[1]] = hwdata1 | {wr_size[1], 29'h0};
		end
		if (!hready0 || !hready1)
			waits = waits + 1;
		if (!slow && (!hready0 && waited[0] || !hready1 && waited[1])) begin
			if (errors < 5)
				$display("cycle %0d: a core waits a second cycle", k);
			errors = errors + 1;
		end
		waited[0] = !hready0;
		waited[1] = !hready1;
		if (hready0) begin
			r = rnd(0);
			htrans0 = r[1:0] == 0 ? 2'b00 : 2'b10;
			hwrite0 = r[2];
			hsize0 = r[8:6] % 3;
			wr_size[0] = hsize0;
			haddr0 = {26'h0, 1'b0, r[5:3], 2'b00};
			rd[0] = htrans0[1] && !hwrite0;
			wr[0] = htrans0[1] && hwrite0;
			rd_reg[0] = haddr0[5:2];
			wr_reg[0] = haddr0[5:2];
		end
		if (hready1) begin
			r = rnd(0);
			htrans1 = r[1:0] == 0 ? 2'b00 : 2'b10;
			hwrite1 = r[2];
			hsize1 = r[8:6] % 3;
			wr_size[1] = hsize1;
			haddr1 = {26'h0, 1'b1, r[5:3], 2'b00};
			rd[1] = htrans1[1] && !hwrite1;
			wr[1] = htrans1[1] && hwrite1;
			rd_reg[1] = haddr1[5:2];
			wr_reg[1] = haddr1[5:2];
		end
		// The write data of the transfers whose data phase starts at this edge.
		@(posedge clk);
		#1;
		if (wr[0] && waited[0] == 0) hwdata0 = rnd(0) & 32'h1fffffff;
		if (wr[1] && waited[1] == 0) hwdata1 = rnd(0) & 32'h1fffffff;
	end
	$display("%0d cycles, %0d with a core waiting, %0d resets, %0d and %0d with hresp",
	         cycles, waits, resets, resps0, resps1);
	if (errors == 0 && waits > 0 && resets > 100 && resps0 > 1000 && resps1 > 1000)
		$display("ok");
	else begin
		$display("FAIL: %0d errors", errors);
		$fatal;
	end
	$finish(0);
end

endmodule

`default_nettype wire
