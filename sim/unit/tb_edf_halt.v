// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// hazard3_edf while the debugger halts the core (docs/edf.md, "Budgets"): the time,
// the cycles toward its next tick, the releases and the budget's count stop, and go on
// at the cycle where they stopped. sim/rp2350's bench has no debug module, so this one
// drives the unit's halted input itself:
//
// - halted at each phase of a tick of 5 cycles, EDFTIME and EDFPHASE hold, and at the
//   end the time is that of the cycles not halted, to the cycle;
// - a periodic slot whose arrival is 10 ticks away is not released while halted, and
//   is released when the time reaches its arrival;
// - claimed at trap level 1, its cycles (EDFRUN) count, not while halted.
//
//   iverilog -g2005 -I hazard3/hdl -o tb_edf_halt sim/unit/tb_edf_halt.v \
//       hazard3/hdl/hazard3_edf.v && vvp tb_edf_halt
//
// Prints "ok" or the first differences, and exits 1 on one.

`timescale 1ns/1ps
`default_nettype none

module tb_edf_halt;

`include "hazard3_csr_addr.vh"

localparam DIV = 4;   // EDFCTRL[31:16]: 5 cycles a tick

reg clk = 0, rst_n = 0;
always #5 clk = !clk;

reg  [11:0] addr = 0;
reg         wen = 0, ren = 0, halted = 0, trap_push = 0;
reg  [31:0] wdata = 0;
wire [31:0] rdata;

hazard3_edf dut (
	.clk (clk), .rst_n (rst_n),
	.addr (addr), .wen_m_mode (wen), .ren_m_mode (ren), .wdata (wdata),
	.wdata_raw (wdata), .rdata (rdata),
	.irq_req (), .irq_overrun (), .utime (),
	.trap_push (trap_push), .trap_pop (1'b0), .halted (halted)
);

integer errors = 0;
task check(input [255:0] what, input [31:0] got, input [31:0] want);
	if (got !== want) begin
		if (errors < 10)
			$display("%0s: %0d, want %0d", what, got, want);
		errors = errors + 1;
	end
endtask

// The cycles the unit has run since EDFCTRL started it: the edges not halted.
reg     counting = 0;
integer k = 0;
always @ (posedge clk)
	if (counting && !halted)
		k <= k + 1;

// A write takes effect at the next edge; a read is of the state before it.
task wr(input [11:0] a, input [31:0] d);
begin
	@(negedge clk); addr = a; wdata = d; wen = 1;
	@(negedge clk); wen = 0; addr = 0;
end
endtask

reg [31:0] r;
task rd(input [11:0] a);
begin
	addr = a; #1 r = rdata;
end
endtask

integer p, n, t, ph, run, arr;
initial begin
	#20 rst_n = 1;
	@(negedge clk); addr = EDFCTRL; wdata = DIV << 16 | 1; wen = 1;
	@(negedge clk); wen = 0; counting = 1;

	// Halted at each phase of the tick, for 37 cycles.
	for (p = 0; p <= DIV; p = p + 1) begin
		rd(EDFPHASE);
		while (r != p) begin
			@(negedge clk); rd(EDFPHASE);
		end
		halted = 1;
		rd(EDFTIME); t = r;
		for (n = 0; n < 37; n = n + 1) begin
			@(negedge clk);
			rd(EDFTIME); check("EDFTIME while halted", r, t);
			rd(EDFPHASE); check("EDFPHASE while halted", r, p);
		end
		halted = 0;
		@(negedge clk);
	end
	rd(EDFTIME); t = r; rd(EDFPHASE); ph = r;
	check("the time, in cycles not halted", t * (DIV + 1) + ph, k);

	// A periodic slot, 10 ticks away, halted for 40 ticks' worth of cycles.
	rd(EDFTIME); arr = r + 10;
	wr(EDFSEL, 0); wr(EDFARR, arr); wr(EDFPER, 100000); wr(EDFDL, 100000);
	wr(EDFCFG, 1);
	halted = 1;
	for (n = 0; n < 40 * (DIV + 1); n = n + 1) begin
		@(negedge clk);
		rd(EDFCFG); check("EDFCFG while halted, nothing released", r, 1);
		rd(EDFOVR); check("EDFOVR while halted", r, 0);
	end
	halted = 0;
	rd(EDFCFG);
	while (r != 32'h7) begin
		@(negedge clk); rd(EDFCFG);
	end
	rd(EDFTIME); check("released at its arrival", r, arr);

	// Claimed at trap level 1, as by its handler: its cycles count, not while halted.
	@(negedge clk); trap_push = 1;
	@(negedge clk); trap_push = 0; addr = EDFNEXT; ren = 1;
	@(negedge clk); ren = 0;
	rd(EDFDONE); check("depth 1 after the claim", r[4:0], 1);
	repeat (10) @(negedge clk);
	rd(EDFRUN); run = r;
	if ((run > 0) !== 1'b1) begin
		$display("EDFRUN: 0 after 10 cycles, the budget does not count");
		errors = errors + 1;
	end
	halted = 1;
	for (n = 0; n < 50; n = n + 1) begin
		@(negedge clk);
		rd(EDFRUN); check("EDFRUN while halted", r, run);
	end
	halted = 0;
	repeat (10) @(negedge clk);
	rd(EDFRUN); check("EDFRUN, 10 cycles after", r, run + 10);
	rd(EDFOVR); check("EDFOVR at the end", r, 0);

	if (errors == 0)
		$display("ok");
	else begin
		$display("FAIL: %0d errors", errors);
		$finish(1);
	end
	$finish(0);
end

endmodule

`default_nettype wire
