// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// hazard3_edf's deadline-monotonic priorities, EDFCTRL bit 3 with EDF_DM at 1
// (docs/xh3edf.md, "EDFCTRL"). The time held by the halted input, moved only by writes
// of EDFTIME:
//
// - a slot of shorter relative deadline preempts one whose absolute deadline is sooner;
// - among equals the lower slot goes first, and preempts the higher, which never
//   preempts it, whatever EDFCTRL bit 1 says;
// - the task given back by EDFDONE is compared by its relative deadline too;
// - an event-driven slot's deadline counts from its release, no server between two, and
//   its next release waits for it;
// - EDFABS still gives the absolute deadline;
// - a unit without EDF_DM, on the same bus, reads the bit 0 and keeps to EDF.
//
//   iverilog -g2005 -I hazard3/hdl -o tb_edf_dm sim/unit/tb_edf_dm.v \
//       hazard3/hdl/hazard3_edf.v && vvp tb_edf_dm
//
// Prints "ok" or the first differences, and exits 1 on one.

`timescale 1ns/1ps
`default_nettype none

module tb_edf_dm;

`include "hazard3_csr_addr.vh"

reg clk = 0, rst_n = 0;
always #5 clk = !clk;

reg  [11:0] addr = 0;
reg         wen = 0, ren = 0;
reg  [31:0] wdata = 0;
wire [31:0] rdata, plain_rdata;
wire [15:0] irq_req, plain_irq;

hazard3_edf #(.EDF_DM (1)) dut (
	.clk (clk), .rst_n (rst_n),
	.addr (addr), .wen_m_mode (wen), .ren_m_mode (ren), .wdata (wdata),
	.wdata_raw (wdata), .rdata (rdata),
	.irq_req (irq_req), .irq_overrun (), .utime (),
	.trap_push (1'b0), .trap_pop (1'b0), .halted (1'b1)
);
hazard3_edf plain (
	.clk (clk), .rst_n (rst_n),
	.addr (addr), .wen_m_mode (wen), .ren_m_mode (ren), .wdata (wdata),
	.wdata_raw (wdata), .rdata (plain_rdata),
	.irq_req (plain_irq), .irq_overrun (), .utime (),
	.trap_push (1'b0), .trap_pop (1'b0), .halted (1'b1)
);

integer errors = 0;
task check(input [511:0] what, input [31:0] got, input [31:0] want);
	if (got !== want) begin
		errors = errors + 1;
		if (errors < 10)
			$display("%0s: 0x%0x, not 0x%0x", what, got, want);
	end
endtask

task wr(input [11:0] a, input [31:0] v);
begin
	@(negedge clk); addr = a; wdata = v; wen = 1;
	@(negedge clk); wen = 0; addr = 0;
end
endtask

reg [31:0] r, plain_r;
task rd(input [11:0] a);   // no side effect: ren low
begin
	@(negedge clk); addr = a;
	#1 r = rdata; plain_r = plain_rdata;
	@(negedge clk); addr = 0;
end
endtask

task claim;
begin
	@(negedge clk); addr = EDFNEXT; ren = 1;
	#1 r = rdata; plain_r = plain_rdata;
	@(negedge clk); ren = 0; addr = 0;
	settle;
end
endtask

task settle; repeat (3) @(negedge clk); endtask

task at(input [31:0] t); begin wr(EDFTIME, t); settle; end endtask
task done; begin wr(EDFDONE, 0); settle; end endtask

task periodic(input [3:0] s, input [31:0] arr, input [31:0] per, input [31:0] dl);
begin
	wr(EDFSEL, s); wr(EDFARR, arr); wr(EDFPER, per); wr(EDFDL, dl); wr(EDFCFG, 1);
end
endtask

task deadline(input [3:0] s); begin wr(EDFSEL, s); rd(EDFABS); end endtask

integer pass;
reg [31:0] t;
localparam NONE = 32'h80000000;

initial begin
	repeat (2) @(negedge clk);
	rst_n = 1;
	rd(EDFCTRL); check("off at reset", r, 0);

	// Twice, EDFCTRL bit 1 clear, then set. The plain unit's stack, which its own order
	// has left otherwise, is compared the first time only.
	for (pass = 0; pass < 2; pass = pass + 1) begin
		t = 20000 * pass;
		wr(EDFTIME, t);
		wr(EDFCTRL, pass ? 11 : 9);
		rd(EDFCTRL); check("the bit reads back", r, pass ? 11 : 9);
		check("not without EDF_DM", plain_r, pass ? 3 : 1);

		periodic(3, t + 100, 100000, 1200);
		periodic(0, t + 1000, 200, 600);
		periodic(1, t + 1100, 100000, 600);
		periodic(6, t + 1250, 100000, 700);
		at(t + 100); claim; check("the longest runs alone", r, 3);
		if (pass == 0) check("under EDF too", plain_r, 3);

		// 0's absolute deadline, 1600, is after 3's, 1300.
		at(t + 1000); check("the shorter deadline preempts", irq_req, 2);
		if (pass == 0) check("not under EDF", plain_irq, 0);
		deadline(0); check("EDFABS is the absolute deadline", r, t + 1600);
		claim; check("claimed", r, 0);
		if (pass == 0) check("nothing to claim under EDF", plain_r, NONE);

		at(t + 1100); check("an equal deadline of a higher slot waits", irq_req, 0);
		done; check("then preempts 3", irq_req, 2);
		claim; check("claimed after 0", r, 1);

		at(t + 1200); check("an equal deadline of a lower slot preempts", irq_req, 4);
		claim; check("claimed over 1", r, 0);
		at(t + 1250); check("a longer deadline waits", irq_req, 0);
		done; check("and still behind 1, given back", irq_req, 0);
		done; check("not behind 3", irq_req, 2);

		// 0 again beside 6, both ready: 0 first; then 1's equal beside it.
		at(t + 1400); claim; check("the shortest of two ready", r, 0);
		done; claim; check("then the other", r, 6);
		done; done;
		wr(EDFSEL, 0); wr(EDFCFG, 0);
		wr(EDFSEL, 3); wr(EDFCFG, 0);
		wr(EDFSEL, 6); wr(EDFCFG, 0);
		periodic(0, t + 1500, 100000, 600);
		periodic(1, t + 1500, 100000, 600);
		at(t + 1500); claim; check("the lower of two equal, ready together", r, 0);
		done; claim; check("then the higher", r, 1);
		done;
		wr(EDFSEL, 0); wr(EDFCFG, 0);
		wr(EDFSEL, 1); wr(EDFCFG, 0);

		// 0 preempted by a shorter one, given back, 1 waiting with 0's deadline.
		periodic(0, t + 2000, 100000, 600);
		periodic(1, t + 2010, 100000, 600);
		periodic(2, t + 2010, 100000, 100);
		at(t + 2000); claim; check("0 runs", r, 0);
		at(t + 2010); claim; check("2 over it", r, 2);
		done; check("1 waits for 0, given back", irq_req, 0);
		done; claim; check("then runs", r, 1);
		done;
		wr(EDFSEL, 0); wr(EDFCFG, 0);
		wr(EDFSEL, 1); wr(EDFCFG, 0);
		wr(EDFSEL, 2); wr(EDFCFG, 0);

		// Two event-driven slots released at the same time, which a write of EDFTIME, as
		// it sets the server too, must not part: no server between them.
		wr(EDFSEL, 4); wr(EDFPER, 0); wr(EDFDL, 50);
		wr(EDFSEL, 5); wr(EDFPER, 0); wr(EDFDL, 700);
		at(t + 5000);
		wr(EDFREL, 5); settle;
		deadline(5); check("5's deadline", r, t + 5700);
		claim; check("5 runs", r, 5);
		wr(EDFREL, 4); settle;
		deadline(4); check("4's deadline, from its own release", r, t + 5050);
		check("4 preempts 5", irq_req, 2);
		claim; check("4 runs", r, 4);
		done;
		wr(EDFREL, 4); settle;
		check("4 released before its last deadline waits", irq_req, 0);
		rd(EDFCFG); check("pending", r, 8);
		at(t + 5050); check("and comes at it", irq_req, 2);
		deadline(4); check("a deadline further", r, t + 5100);
		claim; done; done;

		// 4 released as 5 runs, its absolute deadline after 5's.
		at(t + 7000);
		wr(EDFREL, 5); settle; claim;
		at(t + 7680);
		wr(EDFREL, 4); settle;
		check("4 preempts 5, whose deadline is sooner", irq_req, 2);
		claim; done; done;
		rd(EDFDONE); check("the stack empty", r & 31, 0);
	end

	if (errors == 0)
		$display("ok");
	else begin
		$display("FAIL: %0d", errors);
		$fatal;
	end
	$finish(0);
end

endmodule

`default_nettype wire
