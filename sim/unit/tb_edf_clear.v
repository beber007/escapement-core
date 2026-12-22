// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// hazard3_edf's EDFCFG bit 5, which clears a slot's pending and signal so that an
// event-driven task deleted gets no release after its deletion (docs/xh3edf.md,
// "EDFCFG"). The time held by the halted input, moved only by writes of EDFTIME:
//
// - a release waiting for the slot's deadline, and one kept beside it, cleared: the
//   deadline passes, nothing is released;
// - a release kept for the end of an instance cleared: the instance runs, and ends
//   with nothing released after it;
// - a release waiting whose deadline comes in the very cycle of the write, EDFTIME
//   written in the cycle before: cleared too, not released in that cycle;
// - the slot released again by EDFREL afterwards, as any;
// - the two flags left by a write without bit 5, by one with it to another slot, whose
//   cycle releases slot 2 as any, and by one with it while EDFSEL names a slot the unit
//   does not have.
//
// sim/unit/xh3edf/clear.txt states the first two as a script, replayed by
// tools/xh3edf_replay.sh; the third falls between a script's steps.
//
//   iverilog -g2005 -I hazard3/hdl -o tb_edf_clear sim/unit/tb_edf_clear.v \
//       hazard3/hdl/hazard3_edf.v && vvp tb_edf_clear
//
// Prints "ok" or the first differences, and exits 1 on one.

`timescale 1ns/1ps
`default_nettype none

module tb_edf_clear;

`include "hazard3_csr_addr.vh"

reg clk = 0, rst_n = 0;
always #5 clk = !clk;

reg  [11:0] addr = 0;
reg         wen = 0, ren = 0;
reg  [31:0] wdata = 0;
wire [31:0] rdata;
wire [15:0] irq_req;

hazard3_edf dut (
	.clk (clk), .rst_n (rst_n),
	.addr (addr), .wen_m_mode (wen), .ren_m_mode (ren), .wdata (wdata),
	.wdata_raw (wdata), .rdata (rdata),
	.irq_req (irq_req), .irq_overrun (), .utime (),
	.trap_push (1'b0), .trap_pop (1'b0), .halted (1'b1)
);

integer errors = 0;
task check(input [511:0] what, input [31:0] got, input [31:0] want);
	if (got !== want) begin
		if (errors < 10)
			$display("%0s: 0x%0h, want 0x%0h", what, got, want);
		errors = errors + 1;
	end
endtask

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

task claim;
begin
	@(negedge clk); addr = EDFNEXT; ren = 1;
	@(negedge clk); ren = 0; addr = 0;
end
endtask

task settle;
	repeat (8) @(negedge clk);
endtask

initial begin
	#20 rst_n = 1;
	wr(EDFSEL, 2); wr(EDFDL, 50); wr(EDFCTRL, 3); wr(EDFTIME, 10);

	// Waiting and kept, then cleared: nothing at the deadline.
	wr(EDFREL, 2); settle;
	rd(EDFABS); check("the first instance's deadline", r, 60);
	claim; wr(EDFDONE, 0);
	wr(EDFREL, 2); wr(EDFREL, 2); settle;
	rd(EDFCFG); check("waiting and kept", r, 32'h18);
	wr(EDFCFG, 32'h20); settle;
	rd(EDFCFG); check("both cleared", r, 0);
	wr(EDFTIME, 60); settle;
	rd(EDFCFG); check("nothing released at the deadline", r, 0);
	check("no line raised", irq_req, 0);

	// Kept for the end of an instance, then cleared: the instance runs and ends alone.
	wr(EDFREL, 2); settle;
	rd(EDFCFG); check("released at once", r, 32'h6);
	rd(EDFABS); check("its deadline", r, 110);
	wr(EDFREL, 2); settle;
	rd(EDFCFG); check("kept", r, 32'h16);
	wr(EDFCFG, 32'h20); settle;
	rd(EDFCFG); check("the kept one cleared, the instance stays", r, 32'h6);
	claim; wr(EDFDONE, 0); settle;
	rd(EDFCFG); check("ended, nothing released", r, 0);

	// Waiting, its deadline reached in the cycle of the write: EDFTIME in the cycle
	// before, EDFCFG at once after it.
	wr(EDFREL, 2); settle;
	rd(EDFCFG); check("waiting for 110", r, 32'h8);
	@(negedge clk); addr = EDFTIME; wdata = 110; wen = 1;
	@(negedge clk); addr = EDFCFG; wdata = 32'h20;
	@(negedge clk); wen = 0; addr = 0;
	settle;
	rd(EDFCFG); check("cleared in the cycle its deadline came", r, 0);
	check("no line raised after it", irq_req, 0);

	// The slot serves again.
	wr(EDFREL, 2); settle;
	rd(EDFCFG); check("released again", r, 32'h6);
	rd(EDFABS); check("its deadline from the server", r, 160);

	// Waiting and kept again, then writes that must leave both.
	claim; wr(EDFDONE, 0);
	wr(EDFREL, 2); wr(EDFREL, 2); settle;
	rd(EDFCFG); check("waiting and kept again", r, 32'h18);
	wr(EDFCFG, 0); settle;
	rd(EDFCFG); check("left by a write of 0", r, 32'h18);
	wr(EDFSEL, 3); wr(EDFCFG, 32'h20); settle;
	wr(EDFSEL, 2); rd(EDFCFG); check("left by the clear of slot 3", r, 32'h18);
	wr(EDFSEL, 18); wr(EDFCFG, 32'h20); settle;
	wr(EDFSEL, 2); rd(EDFCFG); check("left by the clear of a slot not there", r, 32'h18);

	// Slot 3 cleared in the cycle slot 2's deadline comes: slot 2 is released.
	wr(EDFSEL, 3);
	@(negedge clk); addr = EDFTIME; wdata = 160; wen = 1;
	@(negedge clk); addr = EDFCFG; wdata = 32'h20;
	@(negedge clk); wen = 0; addr = 0;
	settle;
	wr(EDFSEL, 2); rd(EDFCFG); check("released beside the clear of slot 3", r, 32'h16);

	if (errors == 0)
		$display("ok");
	else begin
		$display("FAIL: %0d", errors);
		$finish(1);
	end
	$finish(0);
end

endmodule

`default_nettype wire
