// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// soc_qmi with the model of the board's flash (spi_flash.v): the JEDEC ID through direct
// mode, in 8 and 16 bits; reads of the XIP against the flash's bytes; an ERROR for a read
// of the XIP in direct mode and for a write; a page programmed and a sector erased
// through direct mode, as software does it, read back through the XIP; the shifting
// stalled by a full DIRECT_RX and going on once it is read; AUTO_CS0N; and CS high for
// a cycle at least between two reads, SCK low at each edge of CS.
//
//   iverilog -g2005 -o tb_qmi fpga/test/tb_qmi.v fpga/test/spi_flash.v fpga/soc_qmi.v
//   vvp tb_qmi
//
// Prints "ok" or the first differences, and exits 1 on one.

`timescale 1ns/1ps
`default_nettype none

module tb_qmi;

reg clk = 0, rst_n = 0;
always #26.667 clk = !clk;   // 18.75 MHz

reg  [31:0] haddr = 0, hwdata = 0, x_haddr = 0;
reg         hsel = 0, hwrite = 0, x_hsel = 0, x_hwrite = 0;
reg  [1:0]  htrans = 0, x_htrans = 0;
wire        hready_resp, hresp, x_hready, x_hresp;
wire [31:0] hrdata, x_hrdata;
wire        csn, sck, mosi;
wire        miso;
pullup (miso);

soc_qmi dut (
	.clk (clk), .rst_n (rst_n),
	.hsel (hsel), .haddr (haddr), .hwrite (hwrite), .htrans (htrans), .hready (1'b1),
	.hwdata (hwdata), .hready_resp (hready_resp), .hresp (hresp), .hrdata (hrdata),
	.x_hsel (x_hsel), .x_haddr (x_haddr), .x_hwrite (x_hwrite), .x_htrans (x_htrans),
	.x_hready (x_hready), .x_hready_resp (x_hready), .x_hresp (x_hresp),
	.x_hrdata (x_hrdata),
	.csn (csn), .sck (sck), .mosi (mosi), .miso (miso)
);

spi_flash flash (.csn (csn), .sck (sck), .mosi (mosi), .miso (miso));

localparam QMI = 32'h400d0000, CSR = QMI, TX = QMI + 4, RX = QMI + 8;
localparam EN = 32'h1, BUSY = 32'h2, ASSERT = 32'h4, AUTO = 32'h40, RXFULL = 32'h20000;
localparam NOPUSH = 32'h100000, WIDE = 32'h40000;

integer errors = 0;

// The module's lines: an if takes an unknown for false, whatever it tests.
always @ (negedge clk) if (rst_n && ^{csn, sck, x_hready, x_hresp} === 1'bx) begin
	if (errors < 5)
		$display("FAIL: an unknown line, at %0t", $time);
	errors = errors + 1;
end

// The registers' bus: no wait and no error, whatever is asked.
always @ (negedge clk) if (rst_n && {hready_resp, hresp} !== 2'b10) begin
	if (errors < 5)
		$display("FAIL: hready_resp %b, hresp %b, at %0t", hready_resp, hresp, $time);
	errors = errors + 1;
end

reg [31:0] v, w;
reg        err;
realtime   rose = 0;

always @ (posedge csn) rose = $realtime;

// The pulses after reset: SCK rises 8 times with CS high before CS first falls.
integer warm_pulses = 0;
reg     selected = 0;
always @ (posedge sck)
	if (rst_n && csn && !selected)
		warm_pulses = warm_pulses + 1;
always @ (negedge csn)
	if (rst_n && !selected) begin
		selected = 1;
		if (warm_pulses < 8) begin
			$display("%0d SCK pulses before the first CS, not 8", warm_pulses);
			errors = errors + 1;
		end
	end
always @ (negedge csn)
	if (rst_n && $realtime - rose < 50.0) begin
		$display("CS high %0t ns only, at %0t", $realtime - rose, $time);
		errors = errors + 1;
	end

task check(input [31:0] got, input [31:0] want, input [8*40-1:0] what);
	if (got !== want) begin
		if (errors < 10)
			$display("%0s: %h, want %h", what, got, want);
		errors = errors + 1;
	end
endtask

task wr(input [31:0] a, input [31:0] d);
begin
	@(negedge clk);
	hsel = 1; haddr = a; hwrite = 1; htrans = 2'b10;
	@(negedge clk);
	hsel = 0; htrans = 0; hwdata = d;
end
endtask

task rd(input [31:0] a, output [31:0] d);
begin
	@(negedge clk);
	hsel = 1; haddr = a; hwrite = 0; htrans = 2'b10;
	@(negedge clk);
	hsel = 0; htrans = 0;
	d = hrdata;
end
endtask

// A transfer on the XIP: its data, and whether it ended in an ERROR.
task xip(input [31:0] a, input write, output [31:0] d, output e);
begin
	@(negedge clk);
	x_hsel = 1; x_haddr = a; x_hwrite = write; x_htrans = 2'b10;
	@(negedge clk);
	x_hsel = 0; x_htrans = 0;
	while (!x_hready)
		@(negedge clk);
	d = x_hrdata;
	e = x_hresp;
end
endtask

task idle;
begin
	rd(CSR, v);
	while (v & BUSY)
		rd(CSR, v);
	check(v & BUSY, 0, "BUSY once idle");
end
endtask

// A command alone, CS asserted around it.
task command(input [7:0] c);
begin
	wr(CSR, EN | ASSERT);
	wr(TX, NOPUSH | c);
	idle;
	wr(CSR, EN);
end
endtask

task wait_wip;
begin
	v = 1;
	while (v & 1) begin
		wr(CSR, EN | ASSERT);
		wr(TX, NOPUSH | 8'h05);
		wr(TX, 8'h00);
		idle;
		rd(RX, v);
		wr(CSR, EN);
	end
end
endtask

integer i;

initial begin
	#20_000_000;
	$display("FAIL: still running at 20 ms, a transfer that never ends");
	$fatal;
end

initial begin
	repeat (3) @(posedge clk);
	rst_n = 1;
	for (i = 0; i < 64; i = i + 1)
		flash.mem[24'h400100 + i] = i * 37 + 5;

	// The JEDEC ID, 8 bits then 16.
	wr(CSR, EN | ASSERT);
	wr(TX, NOPUSH | 8'h9f);
	wr(TX, 8'h00);
	wr(TX, WIDE | 16'h0000);
	idle;
	rd(RX, v); check(v, 32'h9d, "JEDEC, first byte");
	rd(RX, v); check(v, 32'h1860, "JEDEC, 16 bits");
	rd(RX, v); check(v, 32'h0, "an empty DIRECT_RX");
	wr(CSR, 0);
	repeat (2) @(negedge clk);   // the write lands, then CS's register
	check(csn, 1'b1, "CS after ASSERT_CS0N cleared");

	// The XIP.
	for (i = 0; i < 16; i = i + 1) begin
		xip(32'h10400100 + 4 * i, 0, v, err);
		check(v, {flash.mem[24'h400103 + 4 * i], flash.mem[24'h400102 + 4 * i],
		          flash.mem[24'h400101 + 4 * i], flash.mem[24'h400100 + 4 * i]}, "XIP word");
		check(err, 0, "XIP read's response");
	end
	xip(32'h10400102, 0, v, err);
	check(v, {flash.mem[24'h400103], flash.mem[24'h400102], flash.mem[24'h400101],
	          flash.mem[24'h400100]}, "XIP, unaligned address");
	xip(32'h10400100, 1, v, err);
	check(err, 1, "XIP write's ERROR");
	wr(CSR, EN);
	xip(32'h10400100, 0, v, err);
	check(err, 1, "XIP read in direct mode, ERROR");
	wr(CSR, 0);
	xip(32'h10400100, 0, v, err);
	check(err, 0, "XIP read after direct mode");

	// A page programmed: four bytes at 0x401000, then read back.
	command(8'h06);
	wr(CSR, EN | ASSERT);
	wr(TX, NOPUSH | 8'h02);
	wr(TX, NOPUSH | WIDE | 16'h4040);   // 0x40, 0x40: low byte first
	wr(TX, NOPUSH | 8'h00);
	wr(TX, NOPUSH | WIDE | 16'hbbaa);
	wr(TX, NOPUSH | WIDE | 16'hddcc);
	idle;
	wr(CSR, EN);
	wait_wip;
	wr(CSR, 0);
	xip(32'h10404000, 0, v, err);
	check(v, 32'hddccbbaa, "the page programmed");
	// Its sector erased.
	wr(CSR, EN);
	command(8'h06);
	wr(CSR, EN | ASSERT);
	wr(TX, NOPUSH | 8'h20);
	wr(TX, NOPUSH | WIDE | 16'h4040);
	wr(TX, NOPUSH | 8'h00);
	idle;
	wr(CSR, EN);
	wait_wip;
	wr(CSR, 0);
	xip(32'h10404000, 0, v, err);
	check(v, 32'hffffffff, "the sector erased");
	xip(32'h10400100, 0, v, err);
	check(v[7:0], 8'd5, "another sector, kept");

	// A full DIRECT_RX stalls the shifting.
	wr(CSR, EN | ASSERT);
	wr(TX, NOPUSH | 8'h9f);
	for (i = 0; i < 6; i = i + 1) begin
		rd(CSR, v);
		while (v & 32'h400)   // TXFULL
			rd(CSR, v);
		wr(TX, 8'h00);
	end
	repeat (200) @(negedge clk);
	rd(CSR, v);
	check(v & (RXFULL | BUSY), RXFULL | BUSY, "stalled: RXFULL and BUSY");
	rd(RX, v); check(v, 32'h9d, "after the stall, byte 1");
	rd(RX, v); check(v, 32'h60, "byte 2");
	idle;
	for (i = 0; i < 4; i = i + 1) begin
		rd(RX, v); check(v, 32'h18, "bytes 3 to 6");
	end
	wr(CSR, 0);

	// ASSERT_CS0N set while the XIP reads, as the other core would: the read ends whole,
	// then CS rises for its gap before the direct mode's command, which the flash would
	// otherwise take for more of the read.
	fork
		xip(32'h10400100, 0, w, err);
		begin
			repeat (30) @(negedge clk);
			wr(CSR, EN | ASSERT);
			wr(TX, NOPUSH | 8'h9f);
			wr(TX, 8'h00);
		end
	join
	check(w[7:0], 8'd5, "the XIP's read under ASSERT_CS0N");
	check(err, 0, "its response");
	idle;
	rd(RX, v); check(v, 32'h9d, "JEDEC after the XIP's read, CS raised between");
	wr(CSR, 0);

	// A write to a full DIRECT_TX is lost: four entries kept, then shifted out with CS
	// high, which the flash ignores.
	for (i = 0; i < 5; i = i + 1)
		wr(TX, NOPUSH | i);
	rd(CSR, v);
	check(v[14:12], 3'd4, "DIRECT_TX's count after five writes");
	check(v[10], 1'b1, "TXFULL");
	wr(CSR, EN);
	idle;
	rd(CSR, v);
	check(v[14:10], 5'b00010, "DIRECT_TX emptied");
	wr(CSR, 0);

	// AUTO_CS0N: CS for as long as BUSY.
	wr(CSR, EN | AUTO);
	wr(TX, NOPUSH | 8'h05);
	wr(TX, 8'h00);
	idle;
	check(csn, 1'b1, "CS after AUTO_CS0N's transfer");
	rd(RX, v); check(v, 32'h0, "RDSR");
	wr(CSR, 0);

	repeat (10) @(negedge clk);
	errors = errors + flash.errors;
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
