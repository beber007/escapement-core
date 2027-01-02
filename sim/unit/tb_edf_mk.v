// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// hazard3_edf's (m,k)-firm slots, with EDF_MK at 1 (docs/mk-firm.md). The time held by the
// halted input but where the budgets are tested, and moved by writes of EDFTIME, the
// arrival following in the next cycle:
//
// - the pattern, instance i mandatory when i = floor(ceil(i m / k) k / m), for some (m,k)
//   and over two periods of it, with an arrival skipped by an overrun counted;
// - an optional instance is not ready, raises line 15 and no other, and is replaced
//   without an overrun; a mandatory one, ready or running, lowers the line;
// - EDFOPT's try, admit and drop, an arrival of the slot, mandatory or optional, one cycle
//   before, in the same cycle and one after: never waiting and active at once, no
//   instance admitted that the trial did not see;
// - no admission without a trial, of another slot, or while a slot is ready;
// - an admitted instance has its own deadline, under EDF and deadline-monotonic
//   priorities, and EDFCFG's writes clear one waiting;
// - a task over the admission handler is charged, once EDFOPT bit 6 is written, and none
//   over another handler, nor after bit 7;
// - EDFSRV follows the server;
// - a unit without EDF_MK, on the same bus, has every instance mandatory.
//
//   iverilog -g2005 -I hazard3/hdl -o tb_edf_mk sim/unit/tb_edf_mk.v \
//       hazard3/hdl/hazard3_edf.v && vvp tb_edf_mk
//
// Prints "ok" or the first differences, and exits 1 on one.

`timescale 1ns/1ps
`default_nettype none

module tb_edf_mk;

`include "hazard3_csr_addr.vh"

reg clk = 0, rst_n = 0, halted = 1, push = 0, pop = 0;
always #5 clk = !clk;

reg  [11:0] addr = 0;
reg         wen = 0, ren = 0;
reg  [31:0] wdata = 0, raw = 0;   // raw: the operand, which csrrs merges into wdata
wire [31:0] rdata, plain_rdata;
wire [15:0] irq_req, plain_irq;
wire        ovr;

hazard3_edf #(.EDF_DM (1), .EDF_MK (1)) dut (
	.clk (clk), .rst_n (rst_n),
	.addr (addr), .wen_m_mode (wen), .ren_m_mode (ren), .wdata (wdata),
	.wdata_raw (raw), .rdata (rdata),
	.irq_req (irq_req), .irq_overrun (ovr), .utime (),
	.trap_push (push), .trap_pop (pop), .halted (halted)
);
hazard3_edf plain (
	.clk (clk), .rst_n (rst_n),
	.addr (addr), .wen_m_mode (wen), .ren_m_mode (ren), .wdata (wdata),
	.wdata_raw (wdata), .rdata (plain_rdata),
	.irq_req (plain_irq), .irq_overrun (), .utime (),
	.trap_push (push), .trap_pop (pop), .halted (halted)
);

integer errors = 0, checks = 0;
task check(input [639:0] what, input [31:0] got, input [31:0] want);
begin
	checks = checks + 1;
	if (got !== want) begin
		errors = errors + 1;
		if (errors < 10)
			$display("%0t %0s: 0x%0x, not 0x%0x", $time, what, got, want);
	end
end
endtask

// A slot is never both waiting and active, whatever the cycle.
always @ (negedge clk) if (rst_n && |(dut.waiting & dut.active)) begin
	errors = errors + 1;
	if (errors < 10)
		$display("%0t waiting and active: %b %b", $time, dut.waiting, dut.active);
end

// Back to back, a write a cycle: wr leaves the bus at the negedge after its own edge.
task wr(input [11:0] a, input [31:0] v);
begin
	addr = a; wdata = v; raw = v; wen = 1;
	@(negedge clk); wen = 0; addr = 0;
end
endtask

reg [31:0] r, plain_r;
task rd(input [11:0] a);
begin
	addr = a;
	#1 r = rdata; plain_r = plain_rdata;
	@(negedge clk); addr = 0;
end
endtask

task claim;
begin
	addr = EDFNEXT; ren = 1;
	#1 r = rdata; plain_r = plain_rdata;
	@(negedge clk); ren = 0; addr = 0;
	settle;
end
endtask

task settle; repeat (4) @(negedge clk); endtask
task at(input [31:0] t); begin wr(EDFTIME, t); settle; end endtask
task done; begin wr(EDFDONE, 0); settle; end endtask
task traps(input in); begin push = in; pop = !in; @(negedge clk); push = 0; pop = 0; end endtask

task reset;
begin
	rst_n = 0; halted = 1;
	repeat (2) @(negedge clk);
	rst_n = 1;
	@(negedge clk);
end
endtask

task slot(input [3:0] s, input [31:0] arr, input [31:0] per, input [31:0] dl,
	input [7:0] m, input [7:0] k);
begin
	wr(EDFSEL, s); wr(EDFARR, arr); wr(EDFPER, per); wr(EDFDL, dl);
	wr(EDFMK, {8'h0, k ? k - 8'd1 : 8'd0, k, m});
	wr(EDFCFG, 1);
end
endtask

localparam NONE = 32'h80000000, TRIAL = 32'h80000000;
localparam TRY = 32'h10, ADMIT = 32'h20, DROP = 32'h30, ENTER = 32'h40, LEAVE = 32'h80;

function wanted(input integer n, input integer m, input integer k);
	wanted = n == ((n * m + k - 1) / k) * k / m;
endfunction

integer i, want;
task pattern(input integer m, input integer k, input integer over);
begin
	reset;
	wr(EDFCTRL, 1);
	slot(2, 100, 100, 100, m, k);
	rd(EDFMK); check("EDFMK reads back", r, (k - 1) << 16 | k << 8 | m);
	for (i = 0; i < 2 * k + 2; i = i + 1) begin
		at(100 + 100 * i);
		want = wanted(i % k, m, k);
		check("the line of a mandatory instance", irq_req[0], want);
		check("the admission line", irq_req[15], !want);
		rd(EDFOPT); check("waiting", r, want ? 0 : 4);
		rd(EDFCFG); check("ready and active", r, want ? 7 : 1);
		rd(EDFABS); check("its deadline", r, 200 + 100 * i);
		check("no overrun", ovr, 0);
		check("without EDF_MK, each ready", plain_irq[0], 1);
		if (want) begin
			claim; check("claimed", r, 2);
			// The instance of index over runs past the next arrival.
			if (i == over) begin
				i = i + 1;
				at(100 + 100 * i);
				check("the overrun", ovr, 1);
				wr(EDFOVR, 4);
				rd(EDFOPT); check("nothing waits over it", r, 0);
			end
			done;
			rd(EDFCFG); check("ended", r, 1);
		end else begin
			claim; check("nothing to claim", r, NONE);
			rd(EDFCFG); check("not by the unit without EDF_MK", plain_r[1], 0);
			wr(EDFDONE, 0);
		end
	end
end
endtask

// Slot 2, (1,3), with its optional instance 1 waiting, of deadline 290; the next arrival,
// at 300, is optional too, of deadline 390, or mandatory with the accumulator set so.
task optional(input mand);
begin
	reset;
	wr(EDFCTRL, 1);
	slot(2, 100, 100, 90, 1, 3);
	at(100); claim; done;
	at(200);
	rd(EDFOPT); check("one waits", r, 4);
	if (mand) begin wr(EDFSEL, 2); wr(EDFMK, 32'h020301); end
end
endtask

integer op, when, mand, phase;
task around;   // the op one cycle before the arrival (when 0), in its cycle, one after
begin
	optional(mand);
	if (op != 1) begin wr(EDFOPT, TRY | 2); rd(EDFOPT); check("the trial", r, TRIAL | 4); end
	// The write of EDFTIME in one cycle, the arrival at the edge of the next.
	case (when)
	0: begin   // the tick's edge in the cycle of the write
		wr(EDFTIME, 299); halted = 0; wr(EDFOPT, op << 4 | 2); halted = 1;
	end
	1: begin wr(EDFTIME, 300); wr(EDFOPT, op << 4 | 2); end
	2: begin wr(EDFTIME, 300); @(negedge clk); wr(EDFOPT, op << 4 | 2); end
	endcase
	@(negedge clk); @(negedge clk);
	rd(EDFOPT);
	if (op == 2 && when == 0) begin
		// Admitted, and still active at the arrival: an overrun, as of any instance.
		check("admitted before the arrival", r, 0);
		check("then overrun", ovr, 1);
		rd(EDFABS); check("the admitted instance's deadline", r, 290);
		claim; check("and it runs", r, 2);
	end else begin
		check("the arrival's own state", r[15:0], mand ? 0 : 4);
		check("the trial over, but one opened since", r[31], op == 1 && when == 2 && !mand);
		check("no overrun", ovr, 0);
		rd(EDFABS); check("the new deadline", r, 390);
		rd(EDFCFG); check("ready if mandatory", r, mand ? 7 : 1);
		wr(EDFOPT, ADMIT | 2); settle;
		rd(EDFCFG);
		check("admitted only by a trial of this instance", r,
			mand || (op == 1 && when == 2) ? 7 : 1);
	end
end
endtask

initial begin
	@(negedge clk);
	pattern(1, 1, -1); pattern(1, 3, -1); pattern(2, 5, -1); pattern(3, 4, -1);
	pattern(5, 7, -1); pattern(1, 255, -1); pattern(254, 255, -1); pattern(255, 255, -1);
	pattern(2, 5, 0); pattern(3, 4, 1); pattern(5, 7, 4);

	for (op = 1; op <= 3; op = op + 1)
		for (when = 0; when <= 2; when = when + 1)
			for (mand = 0; mand <= 1; mand = mand + 1)
				around;

	// The course of one admitted, then of one dropped.
	optional(0);
	wr(EDFOPT, ADMIT | 2); rd(EDFOPT); check("no admission without a trial", r, 4);
	wr(EDFOPT, DROP | 2); rd(EDFOPT); check("nor drop", r, 4);
	wr(EDFOPT, TRY | 3); rd(EDFOPT); check("no trial of a slot with none", r, 4);
	wr(EDFOPT, TRY | 2); wr(EDFOPT, ADMIT | 3);
	rd(EDFOPT); check("another slot's admission ends the trial alone", r, 4);
	wr(EDFOPT, TRY | 10); rd(EDFOPT); check("no trial of a slot out of range", r, 4);
	wr(EDFOPT, TRY | 2); wr(EDFOPT, ADMIT | 2); settle;
	check("admitted: the line of depth 0 alone", irq_req, 1);
	claim; check("claimed", r, 2);
	rd(EDFOPT); check("none waits", r, 0);
	done;
	at(300); check("the next one waits", irq_req, 16'h8000);
	wr(EDFOPT, TRY | 2); rd(EDFOPT); check("a trial", r, TRIAL | 4);
	addr = EDFOPT; raw = DROP | 2; wdata = 32'h4; wen = 1;   // as csrrs, its operand alone
	@(negedge clk); wen = 0; addr = 0; settle;
	check("dropped: no line", irq_req, 0);
	at(400); check("the mandatory one after", irq_req, 1);

	// Another slot's mandatory instance, ready, then running, under EDF and DM.
	for (phase = 0; phase < 2; phase = phase + 1) begin
		optional(0);
		if (phase) wr(EDFCTRL, 9);
		slot(5, 210, 1000, 500, 0, 0);
		wr(EDFOPT, TRY | 2);
		// The admission one cycle after the other slot's arrival: ready, not yet on a line.
		wr(EDFTIME, 210); @(negedge clk); wr(EDFOPT, ADMIT | 2);
		rd(EDFOPT); check("no admission over a slot ready", r, 4);
		settle; check("the line of the mandatory one alone", irq_req, 1);
		claim; check("it runs, its deadline later", r, 5);
		check("no admission line over a task", irq_req, 0);
		done; check("the line back", irq_req, 16'h8000);
		at(300);
		wr(EDFOPT, TRY | 2); wr(EDFOPT, ADMIT | 2); settle;
		slot(6, 320, 1000, 60, 0, 0);
		claim; check("the admitted one runs", r, 2);
		at(320); check("preempted by a shorter deadline", irq_req, 2);
		claim; check("claimed over it", r, 6);
		done; done;
	end
	// An admitted instance's own deadline orders it: 290, before 295 and after 285.
	optional(0);
	wr(EDFOPT, TRY | 2); wr(EDFOPT, ADMIT | 2);
	slot(5, 200, 1000, 95, 0, 0); slot(6, 200, 1000, 85, 0, 0); settle;
	claim; check("285 first", r, 6); done;
	claim; check("then the admitted, 290", r, 2); done;
	claim; check("then 295", r, 5); done;

	// Two waiting: a trial is of its own slot alone.
	optional(0);
	slot(5, 200, 50, 500, 1, 2); settle;
	rd(EDFOPT); check("the second's first is mandatory", r, 4);
	claim; done; at(250); rd(EDFOPT); check("two wait", r, 32'h24);
	wr(EDFOPT, TRY | 2); wr(EDFOPT, ADMIT | 5);
	rd(EDFOPT); check("no admission by another's trial", r, 32'h24);
	wr(EDFOPT, TRY | 5); wr(EDFOPT, ADMIT | 5); settle;
	rd(EDFOPT); check("by its own", r, 4);
	claim; check("the one admitted", r, 5); done;

	// EDFCFG clears one waiting, and its trial.
	optional(0);
	wr(EDFOPT, TRY | 2);
	wr(EDFSEL, 2); wr(EDFCFG, 32'h20); settle;
	rd(EDFOPT); check("deleted", r, 0);
	check("its line", irq_req, 0);

	// A write of EDFCFG in the cycle of the arrival: it drops an optional one, not a
	// mandatory one.
	for (phase = 0; phase < 2; phase = phase + 1) begin
		reset; wr(EDFCTRL, 1); slot(2, 100, 100, 90, 1, 3);
		at(100); claim; done;
		if (phase == 1) wr(EDFMK, 32'h020301);
		wr(EDFTIME, 200); wr(EDFCFG, 1); settle;
		rd(EDFOPT); check("an optional arrival dropped by EDFCFG", r, 0);
		rd(EDFCFG); check("a mandatory one kept", r, phase == 0 ? 1 : 7);
	end

	// A slot made periodic again keeps the pattern of before, unless EDFMK is written.
	for (phase = 0; phase < 2; phase = phase + 1) begin
		optional(0);
		wr(EDFSEL, 2); wr(EDFCFG, 32'h20);
		wr(EDFARR, 300); if (phase == 1) wr(EDFMK, 0);
		wr(EDFCFG, 1); at(300);
		check("the pattern kept, or cleared", irq_req, phase == 0 ? 32'h8000 : 1);
	end

	// The budget: slot 5 over the admission handler, then over another.
	for (phase = 0; phase < 3; phase = phase + 1) begin
		optional(0);
		slot(5, 210, 1000, 500, 0, 0);
		traps(1);                                   // the handler
		if (phase != 1) wr(EDFOPT, ENTER);
		if (phase == 2) wr(EDFOPT, LEAVE);
		at(210); traps(1); claim;                   // the task, over it
		halted = 0; repeat (20) @(negedge clk); halted = 1;
		rd(EDFRUN); check("charged over the admission handler only", r, phase == 0 ? 20 : 0);
		traps(0); done;
		if (phase != 1) begin
			if (phase == 0) wr(EDFOPT, LEAVE);
			traps(0);
			at(1210); traps(1); claim;              // outside it again
			halted = 0; repeat (20) @(negedge clk); halted = 1;
			rd(EDFRUN); check("charged again outside it", r, 20);
			traps(0); done;
		end
	end

	// The server.
	reset; wr(EDFCTRL, 1);
	wr(EDFSEL, 1); wr(EDFDL, 70);
	at(1000); rd(EDFSRV); check("the server at the time", r, 1000);
	wr(EDFREL, 1); settle;
	rd(EDFSRV); check("the deadline it gave", r, 1070);
	rd(EDFCTRL); wr(EDFSEL, 2); wr(EDFMK, 32'h020301);
	rd(EDFMK); check("no EDFMK without EDF_MK", plain_r, 0);
	check("reads with it", r, 32'h020301);

	$display("%0d checks", checks);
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
