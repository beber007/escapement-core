// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// Xh3edf: the tasks of an earliest-deadline-first kernel scheduled by the core
// (docs/edf.md). Each slot is a task: its next arrival, its period, its relative
// deadline, and, once released, its absolute deadline. A time base counts ticks of
// EDFCTRL[31:16] + 1 cycles. At its arrival a periodic slot is released: it becomes
// ready, its absolute deadline the arrival plus the relative one, its next arrival a
// period on. A slot still active at its arrival counts an overrun, and the new
// instance waits for the old one to end.
//
// The tasks run in the handlers of Xh3irq's external interrupts: the unit drives one
// line per level of preemption, line d at priority d, raised when a ready slot's
// deadline is strictly earlier than that of the task at depth d, the top of the stack
// of running tasks, or equal with EDFCTRL[1] set (any ready slot at depth 0). A handler claims the slot by reading
// EDFNEXT, which pushes it, runs the task, and ends it by writing EDFDONE, which pops
// it. Tasks nest last in, first out, as Escapement's single stack does.
//
// Times are 32 bits and wrap; a time a is before b when a - b, signed, is negative,
// which holds while no two times compared lie 2^31 ticks apart or more.

`default_nettype none

module hazard3_edf #(
	parameter EDF_SLOTS  = 8,    // 1 to 16
	parameter EDF_LEVELS = 16,   // depth of the stack of running tasks, at most 16
	parameter W_DATA     = 32
) (
	input  wire                  clk,
	input  wire                  rst_n,

	input  wire [11:0]           addr,
	input  wire                  wen_m_mode,
	input  wire                  ren_m_mode,
	input  wire [W_DATA-1:0]     wdata,
	output reg  [W_DATA-1:0]     rdata,

	output wire [15:0]           irq_req
);

`include "hazard3_csr_addr.vh"

localparam W_SLOT  = 4;
localparam W_DEPTH = 5;

function before;
	input [31:0] a;
	input [31:0] b;
	reg   [31:0] d;
begin
	d = a - b;
	before = d[31];
end
endfunction

// ----------------------------------------------------------------------------
// Time base

reg [31:0] prescale;    // EDFCTRL[31:16] + 1 cycles a tick
reg [15:0] prescale_div;
reg        enable;
reg        ties;        // EDFCTRL[1]: an equal deadline preempts too, as in Escapement 0.2
reg [31:0] now;
reg [15:0] lead;        // EDFLEAD: ticks by which a periodic release comes early
wire       tick = enable && prescale == {16'h0, prescale_div};

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		prescale <= 32'h0;
		prescale_div <= 16'h0;
		lead <= 16'h0;
		enable <= 1'b0;
		ties <= 1'b0;
		now <= 32'h0;
	end else begin
		if (wen_m_mode && addr == EDFLEAD)
			lead <= wdata[15:0];
		if (wen_m_mode && addr == EDFCTRL) begin
			enable <= wdata[0];
			ties <= wdata[1];
			prescale_div <= wdata[31:16];
			prescale <= 32'h0;
		end else if (enable) begin
			prescale <= tick ? 32'h0 : prescale + 32'h1;
		end
		if (wen_m_mode && addr == EDFTIME) begin
			now <= wdata;
		end else if (tick) begin
			now <= now + 32'h1;
		end
	end
end

// ----------------------------------------------------------------------------
// Slots

reg [W_SLOT-1:0]    sel;
reg [31:0]          arrival  [0:EDF_SLOTS-1];
reg [31:0]          period   [0:EDF_SLOTS-1];
reg [31:0]          reldl    [0:EDF_SLOTS-1];
reg [31:0]          absdl    [0:EDF_SLOTS-1];
reg [EDF_SLOTS-1:0] periodic;
reg [EDF_SLOTS-1:0] ready;
reg [EDF_SLOTS-1:0] active;      // released and not yet ended: ready or on the stack
reg [EDF_SLOTS-1:0] overrun;
// An arrival found its slot still active: the instance is held, its deadline in
// next_absdl, and released as the one before ends (docs/edf.md, "The unit", Overruns).
reg                 sel_ok;     // EDFSEL was written a slot number below EDF_SLOTS
reg [EDF_SLOTS-1:0] late;
reg [31:0]          next_absdl [0:EDF_SLOTS-1];

// The stack of running tasks: depth, and the slot at each level.
reg [W_DEPTH-1:0]   depth;
reg [W_SLOT-1:0]    stack [0:EDF_LEVELS-1];
wire [W_SLOT-1:0]   top = stack[depth - 1'b1];

// The ready slot of the earliest deadline, the lowest index among equals, registered.
reg [W_SLOT-1:0]    best_c;
reg                 best_valid_c;
reg [31:0]          best_dl_c;
integer i;
always @ (*) begin
	best_c = {W_SLOT{1'b0}};
	best_valid_c = 1'b0;
	best_dl_c = 32'h0;
	for (i = 0; i < EDF_SLOTS; i = i + 1) begin
		if (ready[i] && (!best_valid_c || before(absdl[i], best_dl_c))) begin
			best_c = i;
			best_valid_c = 1'b1;
			best_dl_c = absdl[i];
		end
	end
end

reg [W_SLOT-1:0] best;
reg              best_valid;
reg [31:0]       best_dl;
always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		best <= {W_SLOT{1'b0}};
		best_valid <= 1'b0;
		best_dl <= 32'h0;
	end else begin
		best <= best_c;
		best_valid <= best_valid_c;
		best_dl <= best_dl_c;
	end
end

// A release by EDFREL of a slot that is active is lost, as Escapement's
// OSScheduleSuspendedTask leaves a task that is not suspended. EDFSEL addresses the
// slot of EDFARR, EDFPER, EDFDL, EDFABS and EDFCFG; tasks that preempt each other must
// not share it, and the kernel writes it only before the start or with interrupts off.

// A claim takes the registered best, if it is still ready and still preempts.
// A strictly earlier deadline preempts; with EDFCTRL[1] an equal one too, as
// Escapement 0.2's ready queue puts a task arriving before those of its deadline.
wire preempts = best_valid && ready[best] && depth < EDF_LEVELS && (depth == 0 ||
	before(best_dl, absdl[top]) || (ties && best_dl == absdl[top]));
wire claim = ren_m_mode && addr == EDFNEXT && preempts;
wire done = wen_m_mode && addr == EDFDONE && depth != 0;

genvar g;
generate
for (g = 0; g < 16; g = g + 1) begin: req
	assign irq_req[g] = g < EDF_LEVELS && preempts && depth == g;
end
endgenerate

wire [W_SLOT-1:0] wsel = sel;
// A slot number beyond EDF_SLOTS addresses nothing: its writes are dropped, its reads 0.
wire              wsel_ok = sel_ok;
wire [W_SLOT-1:0] wrel = wdata[W_SLOT-1:0];
wire              wrel_ok = wdata < EDF_SLOTS;

// The slot an EDFDONE ends this cycle, unless it releases its late instance at once.
wire [EDF_SLOTS-1:0] ending = done ? {{EDF_SLOTS-1{1'b0}}, 1'b1} << top : {EDF_SLOTS{1'b0}};

always @ (posedge clk or negedge rst_n) begin: slots
	integer s;
	if (!rst_n) begin
		sel <= {W_SLOT{1'b0}};
		sel_ok <= 1'b1;
		periodic <= {EDF_SLOTS{1'b0}};
		ready <= {EDF_SLOTS{1'b0}};
		active <= {EDF_SLOTS{1'b0}};
		overrun <= {EDF_SLOTS{1'b0}};
		late <= {EDF_SLOTS{1'b0}};
		depth <= {W_DEPTH{1'b0}};
		for (s = 0; s < EDF_SLOTS; s = s + 1) begin
			arrival[s] <= 32'h0;
			period[s] <= 32'h0;
			reldl[s] <= 32'h0;
			absdl[s] <= 32'h0;
			next_absdl[s] <= 32'h0;
		end
		for (s = 0; s < EDF_LEVELS; s = s + 1)
			stack[s] <= {W_SLOT{1'b0}};
	end else begin
		// The claim and the end first, so that a release of the same cycle overrides.
		if (claim) begin
			ready[best] <= 1'b0;
			stack[depth] <= best;
			depth <= depth + 1'b1;
		end else if (done) begin
			depth <= depth - 1'b1;
			if (late[top]) begin
				ready[top] <= 1'b1;
				absdl[top] <= next_absdl[top];
				late[top] <= 1'b0;
			end else begin
				active[top] <= 1'b0;
			end
		end
		for (s = 0; s < EDF_SLOTS; s = s + 1)
			if (wen_m_mode && addr == EDFOVR && wdata[s])
				overrun[s] <= 1'b0;
		// Releases, every slot in parallel. With EDFLEAD at k, a slot is released k
		// ticks early, its deadline still counted from the arrival, which EDFSTART
		// gives the handler to wait for. An arrival that finds the slot active, the
		// instance before not yet ended, sets the overrun bit and is held (late),
		// to be released as that instance ends; one that finds an instance held
		// already is dropped. An early release that finds the slot active waits.
		for (s = 0; s < EDF_SLOTS; s = s + 1) begin: rel_slot
			reg act, lt;
			act = active[s] && !(ending[s] && !late[s]);
			lt = late[s] && !ending[s];
			if (periodic[s] && !act && !lt && !before(now + {16'h0, lead}, arrival[s])) begin
				arrival[s] <= arrival[s] + period[s];
				ready[s] <= 1'b1;
				active[s] <= 1'b1;
				absdl[s] <= arrival[s] + reldl[s];
			end else if (periodic[s] && (act || lt) && !before(now, arrival[s])) begin
				arrival[s] <= arrival[s] + period[s];
				overrun[s] <= 1'b1;
				if (!lt) begin
					late[s] <= 1'b1;
					next_absdl[s] <= arrival[s] + reldl[s];
				end
			end
		end
		if (wen_m_mode) case (addr)
			EDFSEL: begin
				sel <= wdata[W_SLOT-1:0];
				sel_ok <= wdata < EDF_SLOTS;
			end
			EDFARR:   if (wsel_ok) arrival[wsel] <= wdata;
			EDFPER:   if (wsel_ok) period[wsel] <= wdata;
			EDFDL:    if (wsel_ok) reldl[wsel] <= wdata;
			EDFCFG:   if (wsel_ok) periodic[wsel] <= wdata[0];
			// The release of an event-driven task, its deadline counted from now; one of
			// its own register, so that a task need not write EDFSEL, which a task
			// preempting it may change.
			EDFREL: if (wrel_ok && !active[wrel]) begin
				ready[wrel] <= 1'b1;
				active[wrel] <= 1'b1;
				absdl[wrel] <= now + reldl[wrel];
			end
			default: begin end
		endcase
	end
end

// ----------------------------------------------------------------------------
// Reads

always @ (*) begin
	rdata = {W_DATA{1'b0}};
	case (addr)
		EDFCTRL: rdata = {prescale_div, 14'h0, ties, enable};
		EDFTIME: rdata = now;
		EDFSEL:  rdata = {{W_DATA-W_SLOT{1'b0}}, sel};
		EDFARR:  rdata = wsel_ok ? arrival[wsel] : 32'h0;
		EDFPER:  rdata = wsel_ok ? period[wsel] : 32'h0;
		EDFDL:   rdata = wsel_ok ? reldl[wsel] : 32'h0;
		EDFABS:  rdata = wsel_ok ? absdl[wsel] : 32'h0;
		EDFCFG:  rdata = wsel_ok ? {28'h0, late[wsel], active[wsel], ready[wsel], periodic[wsel]} : 32'h0;
		EDFOVR:  rdata = {{W_DATA-EDF_SLOTS{1'b0}}, overrun};
		EDFLEAD: rdata = {16'h0, lead};
		// Cycles since the last tick, to time an instant within a tick.
		EDFPHASE: rdata = prescale;
		// The arrival of the task on top: its absolute deadline less its relative one.
		EDFSTART: rdata = depth == 0 ? 32'h0 : absdl[top] - reldl[top];
		// The slot claimed, or bit 31 set when no slot preempts.
		EDFNEXT: rdata = preempts ? {{W_DATA-W_SLOT{1'b0}}, best} : 32'h80000000;
		EDFDONE: rdata = {{W_DATA-W_DEPTH{1'b0}}, depth};
		default: begin end
	endcase
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
