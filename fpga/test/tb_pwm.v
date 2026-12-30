// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// soc_pwm, with a cycle weighing 8 of the RP2350's, as at 18.75 MHz: the period and
// the high time in cycles from DIV, TOP and CC, a fraction in DIV, a DIV below the
// weight; CC and TOP applied at the wrap while the slice runs, at once while stopped;
// the outputs inverted; CTR; EN; the wrap's interrupt; RESETS' bit; a slice not built.

`timescale 1ns/1ps
`default_nettype none

module tb_pwm;

reg clk = 1'b0;
always #5 clk = !clk;
reg rst_n = 1'b0;

reg         hsel = 1'b0, hwrite = 1'b0, held = 1'b1;
reg  [31:0] haddr = 32'h0, hwdata = 32'h0;
reg  [1:0]  htrans = 2'b00;
wire [31:0] hrdata;
wire [7:0]  a, b;
wire        hready_resp, hresp, irq;

// Slices 0, 1, 2 and 4: 3 and 5 to 7 are not built.
soc_pwm #(.WEIGHT(8), .SLICES(8'h17)) dut (
	.clk(clk), .rst_n(rst_n), .held(held),
	.hsel(hsel), .haddr(haddr), .hwrite(hwrite), .htrans(htrans), .hready(1'b1),
	.hwdata(hwdata), .hready_resp(hready_resp), .hresp(hresp), .hrdata(hrdata),
	.a(a), .b(b), .irq(irq)
);

integer errors = 0;

// The module's lines: an if takes an unknown for false, whatever it tests.
always @ (negedge clk) if (rst_n && ^{a, b, irq, hready_resp, hresp} === 1'bx) begin
	if (errors < 5)
		$display("FAIL: an unknown line, at %0t", $time);
	errors = errors + 1;
end

// A wait that never ends is a failure, not a bench that hangs.
initial begin
	#20_000_000;
	$display("FAIL: timeout");
	$finish(0);
end

task check(input ok, input [8*56-1:0] what);
	if (ok !== 1'b1) begin   // an unknown too
		errors = errors + 1;
		$display("FAIL: %0s", what);
	end
endtask

task wr(input [15:0] adr, input [31:0] d);
	begin
		@(negedge clk);
		hsel = 1'b1; haddr = 32'h400a8000 | adr; hwrite = 1'b1; htrans = 2'b10;
		@(negedge clk);
		hsel = 1'b0; htrans = 2'b00; hwdata = d;
		@(negedge clk);
	end
endtask

reg [31:0] rd_v;
task rd(input [15:0] adr);
	begin
		@(negedge clk);
		hsel = 1'b1; haddr = 32'h400a8000 | adr; hwrite = 1'b0; htrans = 2'b10;
		@(negedge clk);
		hsel = 1'b0; htrans = 2'b00;
		rd_v = hrdata;
		@(negedge clk);
	end
endtask

localparam CSR = 16'h00, DIV = 16'h04, CTR = 16'h08, CC = 16'h0c, TOP = 16'h10;
localparam S4 = 16'h50, S3 = 16'h3c;
localparam EN = 16'hf0, INTR = 16'hf4, INTE = 16'hf8, INTF = 16'hfc, INTS = 16'h100;
localparam XOR = 16'h1000, SET = 16'h2000, CLR = 16'h3000;

// Slice 0's output A: the cycle of each rising edge, the cycles from the one before,
// and the cycles it stayed high.
integer now = 0, rise = 0, period = 0, high = 0, rises = 0;
reg     a0 = 1'b0;
always @ (posedge clk) begin
	now = now + 1;
	if (a[0] && !a0) begin
		period = now - rise;
		rise = now;
		rises = rises + 1;
	end
	if (!a[0] && a0)
		high = now - rise;
	a0 <= a[0];
end

task periods(input integer n);
	integer from;
	begin
		from = rises;
		wait (rises == from + n);
		@(negedge clk);
	end
endtask

integer t0;

initial begin
	repeat (3) @(negedge clk);
	rst_n = 1'b1;

	// Held in reset: nothing written, 0 read.
	wr(TOP, 32'h1234);
	rd(TOP); check(rd_v == 32'h0, "held: TOP reads 0");
	held = 1'b0;
	rd(TOP); check(rd_v == 32'hffff, "TOP at reset, the write while held dropped");
	rd(DIV); check(rd_v == 32'h10, "DIV at reset");
	rd(CSR); check(rd_v == 32'h0, "CSR at reset");
	check(a == 8'h0 && b == 8'h0, "outputs low at reset");

	// DIV 8, a count a cycle: TOP 9 a period of 10 cycles, A high 3, B above TOP always.
	wr(DIV, 32'h80);
	wr(TOP, 32'd9);
	wr(CC, {16'd20, 16'd3});
	wr(CSR, 32'h1);
	periods(3);
	check(period == 10, "DIV 8, TOP 9: 10 cycles");
	check(high == 3, "CC 3: 3 cycles high");
	check(b[0], "CC above TOP: always high");
	rd(CC); check(rd_v == {16'd20, 16'd3}, "CC read back");
	rd(CSR); check(rd_v == 32'h1, "CSR read back");
	wr(CSR, 32'hf3);
	rd(CSR); check(rd_v == 32'h1, "CSR: PH_CORRECT, DIVMODE, PH_RET, PH_ADV read 0");

	// DIV 8.5: 16 periods of 10 counts take 170 cycles.
	wr(DIV, 32'h88);
	periods(2);
	t0 = rise;
	periods(16);
	check(rise - t0 == 170, "DIV 8.5: 16 periods in 170 cycles");

	// DIV 64: eight cycles a count.
	wr(DIV, 32'h400);
	periods(3);
	check(period == 80 && high == 24, "DIV 64: 80 cycles, 24 high");

	// DIV 1, below the weight: a count a cycle, as DIV 8.
	wr(DIV, 32'h10);
	periods(3);
	check(period == 10 && high == 3, "DIV 1: a count a cycle");

	// DIV's INT 0 is 256: 32 cycles a count.
	wr(DIV, 32'h00);
	wr(TOP, 32'd1);
	wr(CC, 32'd1);
	periods(3);
	check(period == 64 && high == 32, "DIV 0 is 256: 64 cycles, 32 high");

	// CC and TOP written while it runs wait for the wrap.
	wr(DIV, 32'h80);
	wr(TOP, 32'd39);
	wr(CC, 32'd10);
	periods(3);
	check(period == 40 && high == 10, "TOP 39, CC 10");
	wr(CC, 32'd25);                       // in the first cycles of a period
	wait (!a[0]); repeat (2) @(negedge clk);
	check(high == 10, "CC written while running: this period keeps 10");
	periods(1);
	wait (!a[0]); repeat (2) @(negedge clk);
	check(high == 25, "the next has 25");
	wr(CC, 32'd10);
	periods(2);
	wr(TOP, 32'd19);
	periods(1);
	check(period == 40, "TOP written while running: this period keeps 40");
	periods(1);
	check(period == 20, "the next has 20");
	rd(TOP); check(rd_v == 32'd19, "TOP read back");

	// The wrap's interrupt.
	wr(TOP, 32'd199);
	periods(2);
	wr(INTR, 32'hff);
	rd(INTR); check(rd_v == 32'h0, "INTR cleared");
	check(!irq, "no interrupt, not enabled");
	periods(1);
	rd(INTR); check(rd_v == 32'h1, "INTR: slice 0 wrapped");
	check(!irq, "still not enabled");
	wr(INTE + SET, 32'h1);
	check(irq, "enabled: the interrupt");
	rd(INTS); check(rd_v == 32'h1, "INTS");
	wr(INTR, 32'h1);
	check(!irq, "cleared by a 1 written to INTR");
	periods(1);
	check(irq, "and raised by the next wrap");
	wr(INTE, 32'h0);
	wr(INTR, 32'h1);
	// A wrap in the very cycle a write clears its bit keeps it: the write's data phase
	// in the cycle the counter is at TOP.
	periods(1);
	rd(INTR); check(rd_v == 32'h1, "INTR set by the wrap");
	wait (dut.slice[0].built.ctr == 16'd197); @(negedge clk);
	@(negedge clk);
	hsel = 1'b1; haddr = 32'h400a8000 | INTR; hwrite = 1'b1; htrans = 2'b10;
	@(negedge clk);
	hsel = 1'b0; htrans = 2'b00; hwdata = 32'h1;
	check(dut.slice[0].built.ctr == 16'd199, "the clear lands as the counter wraps");
	@(negedge clk);
	rd(INTR); check(rd_v == 32'h1, "a wrap in the cycle of its clear is kept");
	wr(INTR, 32'h1);
	rd(INTR); check(rd_v == 32'h0, "and cleared after it");
	wr(INTF, 32'h10);
	wr(INTE, 32'hff);
	rd(INTE); check(rd_v == 32'h17, "INTE: the slices built");
	rd(INTS); check(rd_v == 32'h10 && irq, "INTF raises slice 4's");
	wr(INTF, 32'h0);
	wr(INTE, 32'h0);

	// Stopped: the counter holds, CTR is written, CC applies at once, INV inverts.
	wr(CSR + CLR, 32'h1);
	rd(CTR); t0 = rd_v;
	repeat (20) @(negedge clk);
	rd(CTR); check(rd_v == t0, "stopped: the counter holds");
	wr(CTR, 32'd5);
	rd(CTR); check(rd_v == 32'd5, "CTR written");
	wr(CC, {16'd9, 16'd3});
	repeat (2) @(negedge clk);
	check(!a[0] && b[0], "stopped, CTR 5: A low with CC 3, B high with CC 9");
	wr(CC, {16'd4, 16'd6});
	repeat (2) @(negedge clk);
	check(a[0] && !b[0], "CC written while stopped applies at once");
	wr(CSR + SET, 32'hc);
	check(!a[0] && b[0], "A_INV and B_INV");
	rd(CSR); check(rd_v == 32'hc, "CSR read back");
	wr(CSR, 32'h0);

	// EN, the slices together; one not built keeps nothing.
	wr(EN, 32'hfff);
	rd(EN); check(rd_v == 32'h17, "EN: the slices built");
	rd(CSR); check(rd_v == 32'h1, "slice 0's CSR shows EN");
	rd(S4 + CSR); check(rd_v == 32'h1, "slice 4's too");
	wr(EN + CLR, 32'h1);
	rd(EN); check(rd_v == 32'h16, "EN through the CLR alias");
	wr(S3 + TOP, 32'h55);
	rd(S3 + TOP); check(rd_v == 32'h0, "slice 3, not built, reads 0");
	check(!a[3] && !b[3], "and drives nothing");
	rd(16'hf0 + 16'h14); check(rd_v == 32'h0, "IRQ1_INTE reads 0");

	// Slice 4, B: the board's LED. TOP 99, CC 25: a quarter high.
	wr(EN, 32'h0);
	wr(S4 + DIV, 32'h80);
	wr(S4 + TOP, 32'd99);
	wr(S4 + CC, {16'd25, 16'd0});
	wr(S4 + CSR, 32'h1);
	wait (b[4]); wait (!b[4]); wait (b[4]); t0 = now; wait (!b[4]);
	@(negedge clk);
	check(now - t0 == 25, "slice 4's B: 25 cycles high");
	check(!a[4], "its A, CC 0, low");

	// Held again: back to reset.
	held = 1'b1;
	repeat (2) @(negedge clk);
	check(a == 8'h0 && b == 8'h0, "held: outputs low");
	held = 1'b0;
	rd(S4 + CSR); check(rd_v == 32'h0, "CSR back to reset");
	rd(S4 + TOP); check(rd_v == 32'hffff, "TOP back to reset");

	if (errors == 0)
		$display("ok");
	else
		$display("%0d errors", errors);
	$finish(0);
end

endmodule
