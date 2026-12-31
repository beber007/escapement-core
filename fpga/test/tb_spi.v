// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// soc_spi against a device on its lines, in each of the four modes: the frames both
// ways, the select around them, the bit time from CPSDVSR and SCR; frames of 16 and of
// 5 bits; the FIFOs' flags, BSY, the overrun; the loop inside (LBM); RESETS' bit; the
// atomic aliases. A second controller, its tx wired to its rx, at the fastest rate.

`timescale 1ns/1ps
`default_nettype none

module tb_spi;

reg clk = 1'b0;
always #5 clk = !clk;
reg rst_n = 1'b0;

reg         hsel = 1'b0, hsel2 = 1'b0, hwrite = 1'b0, held = 1'b1;
reg  [31:0] haddr = 32'h0, hwdata = 32'h0;
reg  [1:0]  htrans = 2'b00;
wire [31:0] hrdata, hrdata1, hrdata2;
wire        hready_resp, hresp, sck, mosi, csn;
reg         miso = 1'b1;
wire        sck2, loop2, csn2;

soc_spi dut (
	.clk(clk), .rst_n(rst_n), .held(held),
	.hsel(hsel), .haddr(haddr), .hwrite(hwrite), .htrans(htrans), .hready(1'b1),
	.hwdata(hwdata), .hready_resp(hready_resp), .hresp(hresp), .hrdata(hrdata1),
	.sck(sck), .tx(mosi), .csn(csn), .rx(miso)
);

soc_spi looped (
	.clk(clk), .rst_n(rst_n), .held(1'b0),
	.hsel(hsel2), .haddr(haddr), .hwrite(hwrite), .htrans(htrans), .hready(1'b1),
	.hwdata(hwdata), .hready_resp(), .hresp(), .hrdata(hrdata2),
	.sck(sck2), .tx(loop2), .csn(csn2), .rx(loop2)
);
assign hrdata = hrdata1 | hrdata2;

integer errors = 0;

// The module's lines: an if takes an unknown for false, whatever it tests.
always @ (negedge clk) if (rst_n && ^{csn, sck, mosi} === 1'bx) begin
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
	#20_000_000;
	$display("FAIL: timeout");
	$fatal;
end

task check(input ok, input [8*56-1:0] what);
	if (ok !== 1'b1) begin   // an unknown too
		errors = errors + 1;
		$display("FAIL: %0s", what);
	end
endtask

reg second = 1'b0;   // the bus goes to the looped controller

task wr(input [15:0] a, input [31:0] d);
	begin
		@(negedge clk);
		hsel = !second; hsel2 = second;
		haddr = 32'h40080000 | a; hwrite = 1'b1; htrans = 2'b10;
		@(negedge clk);
		hsel = 1'b0; hsel2 = 1'b0; htrans = 2'b00; hwdata = d;
		@(negedge clk);
	end
endtask

reg [31:0] rd_v;
task rd(input [15:0] a);
	begin
		@(negedge clk);
		hsel = !second; hsel2 = second;
		haddr = 32'h40080000 | a; hwrite = 1'b0; htrans = 2'b10;
		@(negedge clk);
		hsel = 1'b0; hsel2 = 1'b0; htrans = 2'b00;
		rd_v = hrdata;
		@(negedge clk);
	end
endtask

localparam CR0 = 16'h00, CR1 = 16'h04, DR = 16'h08, SR = 16'h0c, CPSR = 16'h10,
	IMSC = 16'h14, RIS = 16'h18, MIS = 16'h1c, ICR = 16'h20, DMACR = 16'h24;
localparam XOR = 16'h1000, SET = 16'h2000, CLR = 16'h3000;

task idle;
	begin
		rd(SR);
		while (rd_v[4]) rd(SR);
	end
endtask

// ----------------------------------------------------------------------------
// The device: it answers frame n of a run with s_base + n, and keeps what it was
// sent. It samples on the clock's first edge and changes its line on the second with
// s_cpha 0, the other way round with 1, the clock resting at s_cpol.

reg         s_cpol = 1'b0, s_cpha = 1'b0;
integer     s_n = 8;             // a frame's bits
reg  [15:0] s_base = 16'h0;
reg  [15:0] s_out, s_in;
reg  [15:0] s_got [0:15];
integer     s_bits = 0, s_frames = 0, s_selects = 0, s_stray = 0;
reg         s_watch = 1'b0;      // off while the bench changes the clock's level at rest

always @ (negedge csn) begin
	s_bits = 0;
	s_selects = s_selects + 1;
	s_out = (s_base + s_frames) << (16 - s_n);
	if (!s_cpha)
		miso = s_out[15];
	if (sck != s_cpol)
		s_stray = s_stray + 1;   // selected with the clock not at rest
end

always @ (posedge csn)
	if (s_bits != 0)
		s_stray = s_stray + 1;   // let go in the middle of a frame

always @ (sck) begin
	if (csn)
		s_stray = s_stray + s_watch;   // a clock edge with no select
	else if ((sck != s_cpol) != s_cpha) begin
		s_in = {s_in[14:0], mosi};                  // the sampling edge
		if (s_cpha) begin
			s_bits = s_bits + 1;
			if (s_bits == s_n) begin
				s_got[s_frames & 15] = s_in & (16'hffff >> (16 - s_n));
				s_frames = s_frames + 1;
				s_bits = 0;
				s_out = (s_base + s_frames) << (16 - s_n);
			end
		end
	end else begin
		if (s_cpha) begin
			miso = s_out[15];
			s_out = s_out << 1;
		end else begin
			s_out = s_out << 1;
			miso = s_out[15];
			s_bits = s_bits + 1;
			if (s_bits == s_n) begin
				s_got[s_frames & 15] = s_in & (16'hffff >> (16 - s_n));
				s_frames = s_frames + 1;
				s_bits = 0;
			end
		end
	end
end

// The cycles between two of the clock's rising edges.
integer now = 0, up = 0, bit_cycles = 0;
reg     sck_q = 1'b0;
always @ (posedge clk) begin
	now = now + 1;
	if (sck && !sck_q) begin
		bit_cycles = now - up;
		up = now;
	end
	sck_q <= sck;
end

integer i, mode, f0, sel0;
reg     saw_busy;

initial begin
	repeat (3) @(negedge clk);
	rst_n = 1'b1;

	// Held in reset: nothing written, 0 read.
	wr(CR0, 32'h0707);
	rd(CR0); check(rd_v == 32'h0, "held: CR0 reads 0");
	rd(SR);  check(rd_v == 32'h0, "held: SR reads 0");
	held = 1'b0;
	rd(CR0); check(rd_v == 32'h0, "CR0 at reset, the write while held dropped");
	rd(SR);  check(rd_v == 32'h03, "SR at reset: TFE, TNF");
	rd(RIS); check(rd_v == 32'h08, "RIS at reset: TX");
	check(csn && !sck && s_selects == 0, "the lines at rest");

	// The registers and their aliases.
	wr(CPSR, 32'hff);
	rd(CPSR); check(rd_v == 32'hfe, "CPSDVSR is even");
	wr(CPSR, 32'd4);
	wr(CR0, 32'h0107);                    // SCR 1, 8 bits, mode 0
	wr(CR0 + XOR, 32'h00c0);
	rd(CR0); check(rd_v == 32'h01c7, "CR0 through the XOR alias");
	wr(CR0 + CLR, 32'h00c0);
	rd(CR0); check(rd_v == 32'h0107, "CR0 through the CLR alias");
	wr(DMACR, 32'h3);
	rd(DMACR); check(rd_v == 32'h3, "DMACR kept");
	wr(IMSC, 32'hf);
	rd(IMSC); check(rd_v == 32'hf, "IMSC kept");
	rd(MIS); check(rd_v == 32'h8, "MIS: TX, masked in");
	wr(IMSC, 32'h0);
	wr(DR + SET, 32'h55);
	rd(SR); check(rd_v == 32'h03, "a write of DR through an alias dropped");

	// One frame, mode 0: 8 cycles a bit, the device's answer read back.
	s_base = 16'h00c3;
	s_watch = 1'b1;
	wr(DR, 32'ha5);
	rd(SR); check(rd_v[4] && !rd_v[0], "queued, not enabled: BSY, not TFE");
	check(csn, "and nothing sent");
	wr(CR1 + SET, 32'h2);
	rd(SR); check(rd_v[4], "BSY during the frame");
	idle;
	check(bit_cycles == 8, "CPSDVSR 4, SCR 1: 8 cycles a bit");
	check(s_frames == 1 && s_got[0] == 16'h00a5, "the device got the frame");
	rd(SR); check(rd_v == 32'h07, "SR: a frame received");
	rd(DR); check(rd_v == 32'hc3, "the device's answer");
	rd(SR); check(rd_v == 32'h03, "SR: read");
	rd(DR); check(rd_v == 32'h0, "DR empty reads 0");

	// Each mode: three frames queued together, each way; the select rises between any
	// two with SPH 0, and stays low over the three with SPH 1.
	wr(CPSR, 32'd2);
	for (mode = 0; mode < 4; mode = mode + 1) begin
		idle;
		wr(CR1, 32'h0);
		s_watch = 1'b0;
		wr(CR0, 32'h0007 | mode << 6);
		s_cpol = mode[0]; s_cpha = mode[1];
		s_base = 16'h0010 * (mode + 1);
		f0 = s_frames; sel0 = s_selects;
		repeat (4) @(negedge clk);
		s_watch = 1'b1;
		check(sck == s_cpol, "the clock rests at SPO");
		for (i = 0; i < 3; i = i + 1) wr(DR, 32'h81 + 16 * mode + i);
		wr(CR1, 32'h2);
		idle;
		check(s_frames == f0 + 3, "three frames");
		for (i = 0; i < 3; i = i + 1) begin
			check(s_got[(f0 + i) & 15] == 16'h81 + 16 * mode + i, "the device got each");
			rd(DR); check(rd_v == s_base + f0 + i, "and each answer came back");
		end
		check(s_selects - sel0 == (mode[1] ? 1 : 3), "the select between the frames");
		check(bit_cycles == 2, "CPSDVSR 2, SCR 0: 2 cycles a bit");
	end
	check(s_stray == 0, "no edge without the select, none cut short");

	// Frames of 16 bits, then of 5: what is past a frame's bits is neither sent nor kept.
	idle;
	s_watch = 1'b0;
	wr(CR0, 32'h000f);
	s_cpol = 1'b0; s_cpha = 1'b0; s_n = 16; s_base = 16'hbe00;
	s_watch = 1'b1;
	f0 = s_frames;
	wr(DR, 32'hcafe);
	idle;
	check(s_got[f0 & 15] == 16'hcafe, "16 bits out");
	rd(DR); check(rd_v == 16'hbe00 + f0, "16 bits in");
	wr(CR0, 32'h0004);
	s_n = 5; s_base = 16'h0000;
	f0 = s_frames;
	wr(DR, 32'hfff5);
	idle;
	check(s_got[f0 & 15] == 16'h0015, "5 bits out");
	rd(DR); check(rd_v == (f0 & 31), "5 bits in");

	// The FIFOs: eight frames fill the transmit one, a ninth is dropped; sent, they fill
	// the receive one; a ninth frame then is lost, and says so.
	wr(CR1, 32'h0);
	wr(CR0, 32'h0007);
	s_n = 8; s_base = 16'h0040 - s_frames;
	f0 = s_frames;
	for (i = 0; i < 5; i = i + 1) wr(DR, 32'h20 + i);
	rd(RIS); check(rd_v[3] == 1'b0, "RIS: TX off above half");
	for (i = 5; i < 8; i = i + 1) wr(DR, 32'h20 + i);
	rd(SR); check(rd_v == 32'h10, "SR: the transmit FIFO full");
	wr(DR, 32'h99);
	wr(CR1, 32'h2);
	idle;
	rd(SR); check(rd_v == 32'h0f, "SR: the receive FIFO full");
	check(s_frames == f0 + 8, "eight sent, the ninth dropped");
	rd(RIS); check(rd_v == 32'h0c, "RIS: RX and TX");
	wr(DR, 32'h77);
	idle;
	rd(RIS); check(rd_v[0], "RIS: ROR, a frame on a full FIFO");
	wr(ICR + SET, 32'h1);
	rd(RIS); check(rd_v[0], "ICR through an alias dropped");
	wr(ICR, 32'h1);
	rd(RIS); check(rd_v[0] == 1'b0, "ROR cleared by ICR");
	for (i = 0; i < 8; i = i + 1) begin
		rd(DR); check(rd_v == 32'h40 + i, "the eight kept, in order");
	end
	rd(SR); check(rd_v == 32'h03, "SR: empty again");

	// The loop inside: what goes out comes in, whatever the device answers.
	wr(CR1, 32'h3);
	wr(DR, 32'h5a);
	wr(DR, 32'hc4);
	idle;
	rd(DR); check(rd_v == 32'h5a, "LBM: the first frame back");
	rd(DR); check(rd_v == 32'hc4, "LBM: the second");
	wr(CR1, 32'h2);

	// The second controller, its tx wired to its rx, a bit every two cycles, the
	// fastest: each mode, 16 bits.
	second = 1'b1;
	wr(CPSR, 32'd2);
	for (mode = 0; mode < 4; mode = mode + 1) begin
		wr(CR1, 32'h0);
		wr(CR0, 32'h000f | mode << 6);
		wr(CR1, 32'h2);
		wr(DR, 32'h8001 + mode);
		wr(DR, 32'h7ffe - mode);
		idle;
		rd(DR); check(rd_v == 32'h8001 + mode, "wired back at the fastest rate");
		rd(DR); check(rd_v == 32'h7ffe - mode, "and the frame behind it");
	end
	second = 1'b0;

	// Held again: back to reset.
	wr(DR, 32'h12);
	held = 1'b1;
	repeat (2) @(negedge clk);
	check(csn, "held: the select let go");
	held = 1'b0;
	rd(CR1); check(rd_v == 32'h0, "CR1 back to reset");
	rd(SR);  check(rd_v == 32'h03, "the FIFOs emptied");

	if (errors == 0)
		$display("ok");
	else begin
		$display("FAIL: %0d errors", errors);
		$fatal;
	end
	$finish(0);
end

endmodule
