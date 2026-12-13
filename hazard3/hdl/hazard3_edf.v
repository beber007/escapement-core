// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// Xh3edf: the tasks of an earliest-deadline-first kernel scheduled by the core
// (docs/edf.md). Each slot is a task: its next arrival, its period, its relative
// deadline, and, once released, its absolute deadline. A time base counts ticks of
// EDF_PRESCALE cycles. At its arrival a periodic slot is released: it becomes ready,
// its absolute deadline the arrival plus the relative one, its next arrival a period
// on. A slot still active at its arrival counts an overrun instead.
//
// The tasks run in the handlers of Xh3irq's external interrupts: the unit drives one
// line per level of preemption, line d at priority d, raised when a ready slot's
// deadline is strictly earlier than that of the task at depth d, the top of the stack
// of running tasks (any ready slot at depth 0). A handler claims the slot by reading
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

	output wire [EDF_LEVELS-1:0] irq_req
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
reg [31:0] now;
reg [15:0] lead;        // EDFLEAD: ticks by which a periodic release comes early
wire       tick = enable && prescale == {16'h0, prescale_div};

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		prescale <= 32'h0;
		prescale_div <= 16'h0;
		lead <= 16'h0;
		enable <= 1'b0;
		now <= 32'h0;
	end else begin
		if (wen_m_mode && addr == EDFLEAD)
			lead <= wdata[15:0];
		if (wen_m_mode && addr == EDFCTRL) begin
			enable <= wdata[0];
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
wire preempts = best_valid && ready[best] &&
	(depth == 0 || before(best_dl, absdl[top])) && depth < EDF_LEVELS;
wire claim = ren_m_mode && addr == EDFNEXT && preempts;
wire done = wen_m_mode && addr == EDFDONE && depth != 0;

genvar g;
generate
for (g = 0; g < EDF_LEVELS; g = g + 1) begin: req
	assign irq_req[g] = preempts && depth == g;
end
endgenerate

wire [W_SLOT-1:0] wsel = sel;

always @ (posedge clk or negedge rst_n) begin: slots
	integer s;
	if (!rst_n) begin
		sel <= {W_SLOT{1'b0}};
		periodic <= {EDF_SLOTS{1'b0}};
		ready <= {EDF_SLOTS{1'b0}};
		active <= {EDF_SLOTS{1'b0}};
		overrun <= {EDF_SLOTS{1'b0}};
		depth <= {W_DEPTH{1'b0}};
		for (s = 0; s < EDF_SLOTS; s = s + 1) begin
			arrival[s] <= 32'h0;
			period[s] <= 32'h0;
			reldl[s] <= 32'h0;
			absdl[s] <= 32'h0;
		end
		for (s = 0; s < EDF_LEVELS; s = s + 1)
			stack[s] <= {W_SLOT{1'b0}};
	end else begin
		// Releases, every slot in parallel, on the tick that reaches its arrival.
		for (s = 0; s < EDF_SLOTS; s = s + 1) begin
			// EDFLEAD ticks early, when set: the deadline still counts from the
			// arrival, which EDFSTART gives the handler, to wait for (docs/edf.md).
			if (periodic[s] && !before(now + {16'h0, lead}, arrival[s])) begin
				arrival[s] <= arrival[s] + period[s];
				if (active[s]) begin
					overrun[s] <= 1'b1;
				end else begin
					ready[s] <= 1'b1;
					active[s] <= 1'b1;
					absdl[s] <= arrival[s] + reldl[s];
				end
			end
		end
		if (claim) begin
			ready[best] <= 1'b0;
			stack[depth] <= best;
			depth <= depth + 1'b1;
		end else if (done) begin
			active[top] <= 1'b0;
			depth <= depth - 1'b1;
		end
		if (wen_m_mode) case (addr)
			EDFSEL:   sel <= wdata[W_SLOT-1:0];
			EDFARR:   arrival[wsel] <= wdata;
			EDFPER:   period[wsel] <= wdata;
			EDFDL:    reldl[wsel] <= wdata;
			EDFCFG:   periodic[wsel] <= wdata[0];
			// The release of an event-driven task, its deadline counted from now; one of
			// its own register, so that a task need not write EDFSEL, which a task
			// preempting it may change.
			EDFREL: if (!active[wdata[W_SLOT-1:0]]) begin
				ready[wdata[W_SLOT-1:0]] <= 1'b1;
				active[wdata[W_SLOT-1:0]] <= 1'b1;
				absdl[wdata[W_SLOT-1:0]] <= now + reldl[wdata[W_SLOT-1:0]];
			end
			EDFOVR:   overrun <= overrun & ~wdata[EDF_SLOTS-1:0];
			default: begin end
		endcase
	end
end

// ----------------------------------------------------------------------------
// Reads

always @ (*) begin
	rdata = {W_DATA{1'b0}};
	case (addr)
		EDFCTRL: rdata = {prescale_div, 15'h0, enable};
		EDFTIME: rdata = now;
		EDFSEL:  rdata = {{W_DATA-W_SLOT{1'b0}}, sel};
		EDFARR:  rdata = arrival[wsel];
		EDFPER:  rdata = period[wsel];
		EDFDL:   rdata = reldl[wsel];
		EDFABS:  rdata = absdl[wsel];
		EDFCFG:  rdata = {29'h0, active[wsel], ready[wsel], periodic[wsel]};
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
