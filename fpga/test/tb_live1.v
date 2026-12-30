// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// Core 1 reset while its write waits: in its data phase in soc_sram, or after losing a
// clash there, and held in soc_arbiter. Its data is then the reset's zero, so the
// write must not land, nor go out on the peripherals' bus.
//
//   iverilog -g2005 -o tb_live1 fpga/test/tb_live1.v fpga/soc_sram.v fpga/soc_arbiter.v
//   vvp tb_live1
//
// Prints "ok" or the first fault, and exits 1 on one.

`timescale 1ns/1ps
`default_nettype none

module tb_live1;

reg clk = 0, rst_n = 0, live1 = 1;
always #5 clk = !clk;

reg  [31:0] i0_haddr = 0, d0_haddr = 0, d1_haddr = 0;
reg  [1:0]  d0_htrans = 0, d1_htrans = 0;
reg         d0_hwrite = 0, d1_hwrite = 0;
reg  [31:0] d0_hwdata = 0, d1_hwdata = 0;
wire [31:0] i0_hrdata, i1_hrdata, d0_hrdata, d1_hrdata;
wire        d0_hready, d1_hready;

soc_sram #(.W_WORDS(14)) sram (
	.clk (clk), .rst_n (rst_n), .live1 (live1),
	.i0_haddr (i0_haddr), .i0_htrans (2'b10), .i0_hready (1'b1), .i0_hrdata (i0_hrdata),
	.i1_haddr (32'h0), .i1_htrans (2'b00), .i1_hready (1'b1), .i1_hrdata (i1_hrdata),
	.d0_haddr (d0_haddr), .d0_hwrite (d0_hwrite), .d0_htrans (d0_htrans),
	.d0_hsize (3'd2), .d0_hready (d0_hready), .d0_hready_resp (d0_hready),
	.d0_hwdata (d0_hwdata), .d0_hrdata (d0_hrdata),
	.d1_haddr (d1_haddr), .d1_hwrite (d1_hwrite), .d1_htrans (d1_htrans),
	.d1_hsize (3'd2), .d1_hready (d1_hready), .d1_hready_resp (d1_hready),
	.d1_hwdata (d1_hwdata), .d1_hrdata (d1_hrdata)
);

reg  [1:0]  a_htrans0 = 0, a_htrans1 = 0;
wire [31:0] m_haddr, a_hrdata0, a_hrdata1;
wire [1:0]  m_htrans;
wire        m_hwrite, m_hready, a_ready0, a_ready1, a_resp0, a_resp1;
wire [31:0] m_hwdata;

soc_arbiter arbiter (
	.clk (clk), .rst_n (rst_n), .live1 (live1),
	.hsel0 (1'b1), .haddr0 (32'h40000000), .hwrite0 (1'b1), .hsize0 (3'd2), .htrans0 (a_htrans0),
	.hready0 (a_ready0), .hwdata0 (32'h0), .hready_resp0 (a_ready0), .hresp0 (a_resp0),
	.hrdata0 (a_hrdata0),
	.hsel1 (1'b1), .haddr1 (32'h40000004), .hwrite1 (1'b1), .hsize1 (3'd2), .htrans1 (a_htrans1),
	.hready1 (a_ready1), .hwdata1 (32'h0), .hready_resp1 (a_ready1), .hresp1 (a_resp1),
	.hrdata1 (a_hrdata1),
	.m_haddr (m_haddr), .m_hwrite (m_hwrite), .m_hsize (), .m_htrans (m_htrans), .m_hready (m_hready),
	.m_hwdata (m_hwdata), .m_hready_resp (1'b1), .m_hresp (1'b0), .m_hrdata (32'h0)
);

task fail(input [8*48-1:0] what);
begin
	$display("%0s", what);
	$finish(1);
end
endtask

// Read word w through I0: its address phase now, its data after the next edge.
task read(input [31:0] a, output [31:0] v);
begin
	i0_haddr = a;
	@(posedge clk) #1;
	v = i0_hrdata;
end
endtask

reg [31:0] v;

initial begin
	repeat (2) @(posedge clk);
	#1 rst_n = 1;

	// Core 0 writes the words core 1 will try.
	d0_haddr = 32'h20000000; d0_hwrite = 1; d0_htrans = 2'b10;
	@(posedge clk) #1;
	d0_hwdata = 32'h5a5a5a5a; d0_haddr = 32'h20000014;
	@(posedge clk) #1;
	d0_htrans = 0;
	@(posedge clk) #1;

	// 1. Core 1's write in its data phase when core 1 is reset.
	d1_haddr = 32'h20000000; d1_hwrite = 1; d1_htrans = 2'b10;
	@(posedge clk) #1;
	d1_htrans = 0; d1_hwdata = 0; live1 = 0;
	@(posedge clk) #1;
	live1 = 1;
	read(32'h20000000, v);
	if (v !== 32'h5a5a5a5a) fail("a write of core 1 in reset landed");

	// 2. Core 1's write loses a clash on stripe 1, then core 1 is reset.
	d0_haddr = 32'h20000004; d0_hwrite = 1; d0_htrans = 2'b10;
	d1_haddr = 32'h20000014; d1_hwrite = 1; d1_htrans = 2'b10;
	@(posedge clk) #1;
	d0_htrans = 0; d1_htrans = 0;
	d0_hwdata = 32'h11111111; d1_hwdata = 32'h22222222;
	if (d1_hready !== 1'b0) fail("core 1 did not lose the clash");
	@(posedge clk) #1;
	d1_hwdata = 0; live1 = 0;
	@(posedge clk) #1;
	live1 = 1;
	read(32'h20000014, v);
	if (v !== 32'h5a5a5a5a) fail("a write of core 1 that waited landed after its reset");
	read(32'h20000004, v);
	if (v !== 32'h11111111) fail("core 0's write did not land");

	// 3. Core 1's transfer held in the arbiter when core 1 is reset.
	a_htrans0 = 2'b10; a_htrans1 = 2'b10;
	#1 if (m_htrans !== 2'b10 || m_haddr !== 32'h40000000) fail("core 0 did not go first");
	@(posedge clk) #1;
	a_htrans0 = 0; a_htrans1 = 0;
	if (a_ready1 !== 1'b0) fail("core 1 was not held");
	live1 = 0;
	#1 if (m_htrans !== 2'b00) fail("a held transfer of core 1 in reset went out");
	@(posedge clk) #1;
	live1 = 1;
	#1 if (m_htrans !== 2'b00) fail("a held transfer went out after its reset");

	$display("ok");
	$finish(0);
end

endmodule
