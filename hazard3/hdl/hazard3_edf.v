// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// Xh3edf: the tasks of an earliest-deadline-first kernel scheduled by the core
// (docs/edf.md). Each slot is a task: its next arrival, its period, its relative
// deadline, and, once released, its absolute deadline. A time base counts ticks of
// EDFCTRL[31:16] + 1 cycles. At its arrival a periodic slot is released: it becomes
// ready, its absolute deadline the arrival plus the relative one, its next arrival a
// period on. A slot still active at its arrival overruns, as in Escapement: the unit
// sets its bit of EDFOVR and skips that release, the instance under way keeping its
// deadline. A bit of EDFOVR set raises the core's timer interrupt (mip.MTIP), whose
// handler calls the kernel's overrun hook.
//
// An event-driven slot is released by EDFREL and served, as in Escapement, by a total
// bandwidth server: its deadline is the later of the time and the last deadline the
// server gave, plus its relative deadline (Escapement's workload). A release that
// comes before the slot's previous deadline waits for it. One that finds the slot
// active or already waiting is kept, as Escapement keeps a signal, and releases the
// slot when its instance ends; a second is lost.
//
// The tasks run in the handlers of Xh3irq's external interrupts: the unit drives one
// line per level of preemption, line d at priority d (d + 1 with (m,k)-firm slots, whose
// admission line, the last, takes 0: docs/mk-firm.md), raised when a ready slot's
// deadline is strictly earlier than that of the task at depth d, the top of the stack
// of running tasks, or equal with EDFCTRL[1] set (any ready slot at depth 0). A
// handler claims the slot by reading EDFNEXT, which pushes it, runs the task, and ends
// it by writing EDFDONE, which pops it. Tasks nest last in, first out, as Escapement's single stack does.
//
// With EDF_BUDGET_BITS above 0, each slot has a budget of cycles (EDFBUD). The unit
// counts the cycles each instance runs (EDFUSED), and keeps the longest of them
// (EDFMAX). A cycle counts for the task on top when it runs: the core's level of traps
// equals the depth, so that no handler above it, a task's entry or exit, an overrun or
// an exception, is counted; the task's arrival has come, so that the wait of an early
// release is not; and the core is not halted by the debugger. The handler's own few
// instructions between the claim and the task, and between its return and EDFDONE,
// count, as the task's. The first cycle counted beyond the budget sets the slot's bit in
// EDFOVR[31:16], once an instance, which raises mip.MTIP as an overrun does. A budget
// of 0 sets none, and the cycles are still counted. The counts saturate.
//
// With EDF_DM at 1, EDFCTRL[3] turns the unit to deadline-monotonic priorities: the
// slots are ordered by their relative deadline, the lowest slot first among equals,
// whatever EDFCTRL[1] says. What orders a slot, its key, is written at its release: its
// absolute deadline, or the relative one in this mode. There is no server then: an
// event-driven slot's deadline is the time plus its relative deadline, before which it
// is not released again, as in Escapement. Software sets the bit before any release.
//
// With EDF_MK at 1, EDFMK makes a periodic slot (m,k)-firm (docs/mk-firm.md): of any k
// consecutive arrivals m are mandatory, released as above, and the others optional. An
// optional instance waits, neither ready nor active, until the kernel admits it or drops
// it by EDFOPT, or until the slot's next arrival replaces it, which is no overrun. Line
// 15 is raised while one waits, no slot is ready and the stack is empty.
//
// Times are 32 bits and wrap; a time a is before b when a - b, signed, is negative,
// which holds while no two times compared lie 2^31 ticks apart or more.

`default_nettype none

module hazard3_edf #(
	parameter EDF_SLOTS  = 8,    // 1 to 16
	parameter EDF_LEVELS = 16,   // depth of the stack of running tasks, at most 16
	parameter W_DATA     = 32,
	parameter EDF_BUDGET_BITS = 24,  // 0 for no budgets, else at most 32
	parameter EDF_DM     = 0,    // 1 for deadline-monotonic priorities, under EDFCTRL[3]
	parameter EDF_MK     = 0     // 1 for (m,k)-firm slots, with EDF_SLOTS below 16
) (
	input  wire                  clk,
	input  wire                  rst_n,

	input  wire [11:0]           addr,
	input  wire                  wen_m_mode,
	input  wire                  ren_m_mode,
	input  wire [W_DATA-1:0]     wdata,
	// The value written, not merged with the read: EDFREL's slot, whose read is the
	// time and means nothing to a set or a clear.
	input  wire [W_DATA-1:0]     wdata_raw,
	output reg  [W_DATA-1:0]     rdata,

	output wire [15:0]           irq_req,
	output wire                  irq_overrun,
	// EDFCTRL[2]: U-mode may read EDFTIME, EDFPHASE and EDFRUN (docs/umode.md).
	output wire                  utime,

	// The core enters a trap, leaves one by mret, or is halted by the debugger, which
	// stops the time and the budget's count.
	input  wire                  trap_push,
	input  wire                  trap_pop,
	input  wire                  halted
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

reg [15:0] prescale;    // EDFCTRL[31:16] + 1 cycles a tick
reg [15:0] prescale_div;
reg        enable;
reg        ties;        // EDFCTRL[1]: an equal deadline preempts too, as in Escapement 0.2
reg        utime_r;     // EDFCTRL[2]
assign utime = utime_r;
reg        dm;          // EDFCTRL[3], 0 for good without EDF_DM
reg [31:0] now;
reg [15:0] lead;        // EDFLEAD: ticks by which a periodic release comes early
// The time stops while the debugger halts the core, as dcsr.stoptime says: the tick and
// the cycles toward it, so that the time goes on at the cycle where it stopped.
wire       tick = enable && prescale == prescale_div && !halted;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		prescale <= 16'h0;
		prescale_div <= 16'h0;
		lead <= 16'h0;
		enable <= 1'b0;
		ties <= 1'b0;
		utime_r <= 1'b0;
		dm <= 1'b0;
		now <= 32'h0;
	end else begin
		if (wen_m_mode && addr == EDFLEAD)
			lead <= wdata[15:0];
		if (wen_m_mode && addr == EDFCTRL) begin
			enable <= wdata[0];
			ties <= wdata[1];
			utime_r <= wdata[2];
			dm <= |EDF_DM && wdata[3];
			prescale_div <= wdata[31:16];
			prescale <= 16'h0;
		end else if (enable && !halted) begin
			prescale <= tick ? 16'h0 : prescale + 16'h1;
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
reg [31:0]          key      [0:EDF_SLOTS-1];   // what orders the slots, with EDF_DM
reg [EDF_SLOTS-1:0] periodic;
reg [EDF_SLOTS-1:0] ready;
reg [EDF_SLOTS-1:0] active;      // released and not yet ended: ready or on the stack
reg [EDF_SLOTS-1:0] overrun;     // an arrival found the slot active (EDFOVR)
reg [EDF_SLOTS-1:0] pending;     // an event-driven release waiting for the last deadline
reg [EDF_SLOTS-1:0] past;        // the slot's deadline has passed, kept so as not to wrap
reg [EDF_SLOTS-1:0] signal;      // a release kept for when the instance ends
reg [31:0]          tbs;         // the server's last deadline, never behind the time
// (m,k)-firm slots, with EDF_MK; all three numbers 0 for a slot whose instances are all
// mandatory. mk_acc gains m at each arrival, mandatory when it reaches k, less k then.
reg [7:0]           mk_m     [0:EDF_SLOTS-1];
reg [7:0]           mk_k     [0:EDF_SLOTS-1];
reg [7:0]           mk_acc   [0:EDF_SLOTS-1];
reg [EDF_SLOTS-1:0] waiting;     // an optional instance has come, not admitted
reg                 trial;       // the kernel tests trial_slot's, the same since EDFOPT's try
reg [W_SLOT-1:0]    trial_slot;
reg                 admission;   // the line that asks the kernel for a test
reg                 sel_ok;      // EDFSEL was written a slot number below EDF_SLOTS

// The stack of running tasks: depth, and the slot at each level.
reg [W_DEPTH-1:0]   depth;
reg [W_SLOT-1:0]    stack [0:EDF_LEVELS-1];
wire [W_SLOT-1:0]   top = stack[depth - 1'b1];
// The key of the top, kept as a copy that every write of a key follows, so that the test
// that the best preempts does not read the keys through the stack; and the top itself.
// Without EDF_DM the key is absdl, and the registers of key go.
reg  [31:0]         top_key;
reg  [W_SLOT-1:0]   top_slot;

// The ready slot of the earliest key, the lowest index among equals, registered.
reg [W_SLOT-1:0]    best_c;
reg                 best_valid_c;
reg [31:0]          best_key_c;
reg [31:0]          key_i;
integer i;
always @ (*) begin
	best_c = {W_SLOT{1'b0}};
	best_valid_c = 1'b0;
	best_key_c = 32'h0;
	key_i = 32'h0;
	for (i = 0; i < EDF_SLOTS; i = i + 1) begin
		key_i = |EDF_DM ? key[i] : absdl[i];
		if (ready[i] && (!best_valid_c || before(key_i, best_key_c))) begin
			best_c = i;
			best_valid_c = 1'b1;
			best_key_c = key_i;
		end
	end
end

reg [W_SLOT-1:0] best;
reg              best_valid;
reg [31:0]       best_key;
always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		best <= {W_SLOT{1'b0}};
		best_valid <= 1'b0;
		best_key <= 32'h0;
	end else begin
		best <= best_c;
		best_valid <= best_valid_c;
		best_key <= best_key_c;
	end
end

// EDFSEL addresses the slot of EDFARR to EDFCFG, EDFBUD to EDFMAX and EDFMK; tasks that
// preempt each other must not share it, and the kernel writes it only before the start
// or with interrupts off.

// A claim takes the registered best, if it is still ready and still preempts.
// A strictly earlier deadline preempts; with EDFCTRL[1] an equal one too, as
// Escapement 0.2's ready queue puts a task arriving before those of its deadline. Under
// deadline-monotonic priorities an equal one preempts from a lower slot alone.
wire equal_preempts = dm ? best < top_slot : ties;
wire preempts = best_valid && ready[best] && depth < EDF_LEVELS && (depth == 0 ||
	before(best_key, top_key) || (equal_preempts && best_key == top_key));
wire claim = ren_m_mode && addr == EDFNEXT && preempts;
wire done = wen_m_mode && addr == EDFDONE && depth != 0;
// The slot on top after this cycle, whose key top_key copies.
wire [W_SLOT-1:0] top_next = claim ? best : done ? stack[depth - 2'd2] : top;

genvar g;
generate
for (g = 0; g < 16; g = g + 1) begin: req
	assign irq_req[g] = g < EDF_LEVELS && preempts && depth == g ||
		|EDF_MK && g == 15 && admission;
end
endgenerate

wire [W_SLOT-1:0] wsel = sel;
// A slot number beyond EDF_SLOTS addresses nothing: its writes are dropped, its reads 0.
wire              wsel_ok = sel_ok;
wire [W_SLOT-1:0] wrel = wdata_raw[W_SLOT-1:0];
wire              wrel_ok = wdata_raw < EDF_SLOTS;

// The slot an EDFDONE ends this cycle: an arrival in the same cycle releases it.
wire [EDF_SLOTS-1:0] ending = done ? {{EDF_SLOTS-1{1'b0}}, 1'b1} << top : {EDF_SLOTS{1'b0}};

// Event-driven releases, by EDFREL or by the end of an instance that a release was kept
// for. A release by EDFREL of a slot active or waiting is kept, once, as Escapement's
// OSScheduleSuspendedTask leaves its SIGNAL marker for a task not suspended, which
// EnqueueEventTask takes when the task suspends; EDFREL ignores a periodic slot. A
// release before the slot's last deadline waits for it, as in EscapementHard.c's
// EmptyRescheduleSynchronousTaskList. One release a cycle takes the server: that of
// EDFREL or EDFDONE, else the waiting slot of lowest index whose deadline has come.
wire [EDF_SLOTS-1:0] dl_passed;
generate
for (g = 0; g < EDF_SLOTS; g = g + 1) begin: dl
	assign dl_passed[g] = past[g] || !before(now, absdl[g]);
end
endgenerate

wire rel_write = wen_m_mode && addr == EDFREL && wrel_ok && !periodic[wrel];
wire rel_keep  = rel_write && (active[wrel] || pending[wrel]);
wire rel_kept  = done && !periodic[top] && signal[top];
wire [W_SLOT-1:0] sw_slot = done ? top : wrel;
wire sw_rel    = (rel_write && !rel_keep) || rel_kept;
wire rel_now   = sw_rel && dl_passed[sw_slot];
wire rel_defer = sw_rel && !dl_passed[sw_slot];

// EDFCFG written with bit 5 set clears the slot's pending and signal: an event-driven
// task deleted gets no release after the write (docs/ideas.md, "Deleting a task"). A
// release waiting whose deadline comes in the cycle of the write is cleared too.
wire                 cfg_clear = wen_m_mode && addr == EDFCFG && wsel_ok && wdata[5];
wire [EDF_SLOTS-1:0] cleared = cfg_clear ? {{EDF_SLOTS-1{1'b0}}, 1'b1} << wsel
                                         : {EDF_SLOTS{1'b0}};
wire [EDF_SLOTS-1:0] waited = pending & dl_passed & ~cleared;
reg  [W_SLOT-1:0]    waited_slot;
integer j;
always @ (*) begin
	waited_slot = {W_SLOT{1'b0}};
	for (j = EDF_SLOTS - 1; j >= 0; j = j - 1)
		if (waited[j])
			waited_slot = j;
end

wire              rel = rel_now || |waited;
wire [W_SLOT-1:0] rel_slot = rel_now ? sw_slot : waited_slot;
wire [31:0]       tbs_now = dm || before(tbs, now) ? now : tbs;
wire [31:0]       rel_dl = tbs_now + reldl[rel_slot];
wire [31:0]       rel_key = dm ? reldl[rel_slot] : rel_dl;

// EDFOPT written: a slot in 3:0 and what to do in 5:4. An admission needs no slot ready:
// one that arrived before the kernel read its next arrival, and has not run yet, is in
// none of the kernel's sums.
localparam OPT_TRY = 2'd1, OPT_ADMIT = 2'd2, OPT_DROP = 2'd3;
wire              opt_write = |EDF_MK && wen_m_mode && addr == EDFOPT;
wire [1:0]        opt = opt_write && wrel < EDF_SLOTS ? wdata_raw[5:4] : 2'd0;
wire              opt_tried = trial && trial_slot == wrel && waiting[wrel];
wire              admit = opt == OPT_ADMIT && opt_tried && ~|ready;
wire              drop = opt == OPT_DROP && opt_tried;
wire [W_SLOT-1:0] trial_next = opt == OPT_TRY ? wrel : trial_slot;

// When the task on top came: a periodic task's arrival, its absolute deadline less
// its relative one, or an event-driven task's release.
wire [31:0] start_top = periodic[top] ? absdl[top] - reldl[top] : arrival[top];

always @ (posedge clk or negedge rst_n) begin: slots
	integer s;
	if (!rst_n) begin
		sel <= {W_SLOT{1'b0}};
		sel_ok <= 1'b1;
		periodic <= {EDF_SLOTS{1'b0}};
		ready <= {EDF_SLOTS{1'b0}};
		active <= {EDF_SLOTS{1'b0}};
		overrun <= {EDF_SLOTS{1'b0}};
		pending <= {EDF_SLOTS{1'b0}};
		past <= {EDF_SLOTS{1'b0}};
		signal <= {EDF_SLOTS{1'b0}};
		waiting <= {EDF_SLOTS{1'b0}};
		trial <= 1'b0;
		trial_slot <= {W_SLOT{1'b0}};
		admission <= 1'b0;
		tbs <= 32'h0;
		depth <= {W_DEPTH{1'b0}};
		top_key <= 32'h0;
		top_slot <= {W_SLOT{1'b0}};
		for (s = 0; s < EDF_SLOTS; s = s + 1) begin
			arrival[s] <= 32'h0;
			period[s] <= 32'h0;
			reldl[s] <= 32'h0;
			absdl[s] <= 32'h0;
			key[s] <= 32'h0;
			mk_m[s] <= 8'h0;
			mk_k[s] <= 8'h0;
			mk_acc[s] <= 8'h0;
		end
		for (s = 0; s < EDF_LEVELS; s = s + 1)
			stack[s] <= {W_SLOT{1'b0}};
	end else begin
		top_slot <= top_next;
		// The claim and the end first, so that a release of the same cycle overrides.
		if (claim) begin
			ready[best] <= 1'b0;
			stack[depth] <= best;
			depth <= depth + 1'b1;
			top_key <= best_key;   // still best's: a key moves only as its slot is released
		end else if (done) begin
			depth <= depth - 1'b1;
			top_key <= |EDF_DM ? key[stack[depth - 2'd2]] : absdl[stack[depth - 2'd2]];
			active[top] <= 1'b0;
		end
		for (s = 0; s < EDF_SLOTS; s = s + 1)
			if (wen_m_mode && addr == EDFOVR && wdata[s])
				overrun[s] <= 1'b0;
		past <= dl_passed;
		// Before the arrivals, so that one of the same cycle wins.
		admission <= |waiting && ~|ready && depth == 0;
		if (admit || drop)
			waiting[wrel] <= 1'b0;
		if (admit) begin
			ready[wrel] <= 1'b1;
			active[wrel] <= 1'b1;
		end
		if (opt != 2'd0)
			trial <= opt == OPT_TRY && waiting[wrel];
		trial_slot <= trial_next;
		// Releases, every slot in parallel. With EDFLEAD at k, a slot is released k
		// ticks early, its deadline still counted from the arrival, which EDFSTART
		// gives the handler to wait for. An arrival that finds the slot active, the
		// instance before not yet ended, overruns: it sets the overrun bit and is
		// skipped, as in Escapement (EscapementHard.h, "OVERRUNS"). An early release
		// that finds the slot active waits for the arrival, and overruns only then.
		for (s = 0; s < EDF_SLOTS; s = s + 1) begin: arrive
			reg act;
			reg mandatory;
			reg [8:0] acc;
			act = active[s] && !ending[s];
			acc = {1'b0, mk_acc[s]} + {1'b0, mk_m[s]};
			mandatory = ~|EDF_MK || acc >= {1'b0, mk_k[s]};
			if (mandatory)
				acc = acc - {1'b0, mk_k[s]};
			if (periodic[s] && !act && !before(now + {16'h0, lead}, arrival[s])) begin
				arrival[s] <= arrival[s] + period[s];
				ready[s] <= mandatory;
				active[s] <= mandatory;
				waiting[s] <= !mandatory;
				if (|EDF_MK)
					mk_acc[s] <= acc[7:0];
				if (trial_next == s)
					trial <= 1'b0;
				absdl[s] <= arrival[s] + reldl[s];
				key[s] <= dm ? reldl[s] : arrival[s] + reldl[s];
				if (s == top_next)
					top_key <= dm ? reldl[s] : arrival[s] + reldl[s];
				past[s] <= 1'b0;
			end else if (periodic[s] && act && !before(now, arrival[s])) begin
				arrival[s] <= arrival[s] + period[s];   // the release skipped
				overrun[s] <= 1'b1;
				if (|EDF_MK)
					mk_acc[s] <= acc[7:0];   // it counts in the pattern
			end
		end
		if (rel) begin
			ready[rel_slot] <= 1'b1;
			active[rel_slot] <= 1'b1;
			pending[rel_slot] <= 1'b0;
			past[rel_slot] <= 1'b0;
			arrival[rel_slot] <= now;
			absdl[rel_slot] <= rel_dl;
			key[rel_slot] <= rel_key;
			if (rel_slot == top_next)
				top_key <= rel_key;
		end
		if (rel_defer)
			pending[sw_slot] <= 1'b1;
		if (rel_keep)
			signal[wrel] <= 1'b1;
		if (rel_kept)
			signal[top] <= 1'b0;
		// A release keeps its deadline in the server even when EDFTIME is written.
		if (rel)
			tbs <= rel_dl;
		else if (wen_m_mode && addr == EDFTIME)
			tbs <= wdata;
		else
			tbs <= tbs_now;
		if (wen_m_mode) case (addr)
			EDFSEL: begin
				sel <= wdata[W_SLOT-1:0];
				sel_ok <= wdata < EDF_SLOTS;
			end
			EDFARR:   if (wsel_ok) arrival[wsel] <= wdata;
			EDFPER:   if (wsel_ok) period[wsel] <= wdata;
			EDFDL:    if (wsel_ok) reldl[wsel] <= wdata;
			EDFCFG:   if (wsel_ok) begin
				periodic[wsel] <= wdata[0];
				waiting[wsel] <= 1'b0;
				if (trial_slot == wsel)
					trial <= 1'b0;
			end
			EDFMK:    if (|EDF_MK && wsel_ok) begin
				mk_m[wsel] <= wdata[7:0];
				mk_k[wsel] <= wdata[15:8];
				mk_acc[wsel] <= wdata[23:16];
			end
			default: begin end
		endcase
		// After the releases above: no event-driven release of this cycle reaches the slot
		// cleared, EDFREL and EDFDONE being other writes, and waited leaving it out. A
		// periodic slot's arrival does, as when 0 is written, but an optional one, which
		// any write of EDFCFG drops.
		if (cfg_clear) begin
			pending[wsel] <= 1'b0;
			signal[wsel] <= 1'b0;
		end
	end
end

// ----------------------------------------------------------------------------
// Budgets

localparam HAVE_BUDGET = EDF_BUDGET_BITS > 0;
localparam WB = HAVE_BUDGET ? EDF_BUDGET_BITS : 1;

// The level of traps: entered, less those left by mret. The windows' pointer does not
// do, as it moves only with MWINDOWS set; nor does meicontext, which the overrun's
// trap leaves as it is. The handler that tests the optional instances runs below the
// tasks that preempt it: EDFOPT's bit 6 takes it out of the level as it starts, and bit 7
// puts it back before its mret, both with interrupts off. A write of EDFCTRL sets it to 0: the kernel writes it outside
// any trap, which puts it right if a trap was ever left without mret.
reg [W_DEPTH-1:0] trap_level;
// The task on top has come: registered, out of the counter's path, and cleared for a
// cycle as the top changes.
reg               started;
wire              charge = HAVE_BUDGET && depth != 0 && trap_level == depth && started &&
                           !halted;

reg [WB-1:0]        budget  [0:EDF_SLOTS-1];
reg [WB-1:0]        used    [0:EDF_SLOTS-1];   // of the last instance, or of one preempted
reg [WB-1:0]        left_of [0:EDF_SLOTS-1];   // the budget left of one preempted
reg [WB-1:0]        longest [0:EDF_SLOTS-1];
reg [EDF_SLOTS-1:0] spent;      // the budget's bit set, or the budget 0: set no more
reg [EDF_SLOTS-1:0] budget_ovr;
// The task on top's counts, kept apart from the slots' so that only one counter runs.
reg [WB-1:0]        cur;
reg [WB-1:0]        left;
wire [W_SLOT-1:0]   below = stack[depth - 2'd2];
wire                ovr_write = wen_m_mode && addr == EDFOVR;

always @ (posedge clk or negedge rst_n) begin: budgets
	integer s;
	if (!rst_n) begin
		trap_level <= {W_DEPTH{1'b0}};
		started <= 1'b0;
		spent <= {EDF_SLOTS{1'b0}};
		budget_ovr <= {EDF_SLOTS{1'b0}};
		cur <= {WB{1'b0}};
		left <= {WB{1'b0}};
		for (s = 0; s < EDF_SLOTS; s = s + 1) begin
			budget[s] <= {WB{1'b0}};
			used[s] <= {WB{1'b0}};
			left_of[s] <= {WB{1'b0}};
			longest[s] <= {WB{1'b0}};
		end
	end else begin
		if (wen_m_mode && addr == EDFCTRL)
			trap_level <= {W_DEPTH{1'b0}};
		else if (trap_push)
			trap_level <= trap_level + 1'b1;
		else if (trap_pop && trap_level != 0)
			trap_level <= trap_level - 1'b1;
		else if (opt_write && wdata_raw[6])
			trap_level <= trap_level - 1'b1;
		else if (opt_write && wdata_raw[7])
			trap_level <= trap_level + 1'b1;
		started <= !claim && !done && depth != 0 && !before(now, start_top);
		for (s = 0; s < EDF_SLOTS; s = s + 1)
			if (ovr_write && wdata[16 + s])
				budget_ovr[s] <= 1'b0;
		if (claim) begin
			if (depth != 0) begin
				used[top] <= cur;
				left_of[top] <= left;
			end
			cur <= {WB{1'b0}};
			left <= budget[best];
			spent[best] <= budget[best] == {WB{1'b0}};
		end else if (done) begin
			used[top] <= cur;
			if (cur > longest[top])
				longest[top] <= cur;
			if (depth > 1) begin
				cur <= used[below];
				left <= left_of[below];
			end
		end else if (charge) begin
			if (~cur != {WB{1'b0}})
				cur <= cur + 1'b1;
			if (left != {WB{1'b0}}) begin
				left <= left - 1'b1;
			end else if (!spent[top]) begin
				spent[top] <= 1'b1;
				budget_ovr[top] <= 1'b1;
			end
		end
		if (wen_m_mode && wsel_ok && addr == EDFBUD)
			budget[wsel] <= wdata[WB-1:0];
		if (wen_m_mode && wsel_ok && addr == EDFMAX)
			longest[wsel] <= wdata[WB-1:0];
	end
end

assign irq_overrun = |overrun || |budget_ovr;

// ----------------------------------------------------------------------------
// Reads

always @ (*) begin
	rdata = {W_DATA{1'b0}};
	case (addr)
		EDFCTRL: rdata = {prescale_div, 12'h0, dm, utime_r, ties, enable};
		EDFTIME: rdata = now;
		EDFSEL:  rdata = {{W_DATA-W_SLOT{1'b0}}, sel};
		EDFARR:  rdata = wsel_ok ? arrival[wsel] : 32'h0;
		EDFPER:  rdata = wsel_ok ? period[wsel] : 32'h0;
		EDFDL:   rdata = wsel_ok ? reldl[wsel] : 32'h0;
		EDFABS:  rdata = wsel_ok ? absdl[wsel] : 32'h0;
		EDFCFG:  rdata = wsel_ok ? {27'h0, signal[wsel], pending[wsel], active[wsel], ready[wsel], periodic[wsel]} : 32'h0;
		EDFOVR:  rdata = budget_ovr << 16 | overrun;
		EDFLEAD: rdata = {16'h0, lead};
		// Cycles since the last tick, to time an instant within a tick.
		EDFPHASE: rdata = {16'h0, prescale};
		EDFSTART: rdata = depth == 0 ? 32'h0 : start_top;
		EDFBUD:  rdata = HAVE_BUDGET && wsel_ok ? budget[wsel] : 32'h0;
		EDFUSED: rdata = HAVE_BUDGET && wsel_ok ? (depth != 0 && wsel == top ? cur : used[wsel]) : 32'h0;
		EDFMAX:  rdata = HAVE_BUDGET && wsel_ok ? longest[wsel] : 32'h0;
		EDFRUN:  rdata = HAVE_BUDGET && depth != 0 ? cur : 32'h0;
		EDFMK:   rdata = |EDF_MK && wsel_ok ? {8'h0, mk_acc[wsel], mk_k[wsel], mk_m[wsel]} : 32'h0;
		// The slots waiting, and in bit 31 whether the trial stands.
		EDFOPT:  rdata = |EDF_MK ? {trial, 31'h0} | waiting : 32'h0;
		EDFSRV:  rdata = |EDF_MK ? tbs : 32'h0;
		// The time, as EDFTIME: csrrw gives the time a release by EDFREL counted from.
		EDFREL:  rdata = now;
		// The slot claimed, or bit 31 set when no slot preempts.
		EDFNEXT: rdata = preempts ? {{W_DATA-W_SLOT{1'b0}}, best} : 32'h80000000;
		// The depth, and the slot on top in 11:8, for the kernel to tell which task runs.
		EDFDONE: rdata = {{W_DATA-12{1'b0}}, depth == 0 ? 4'h0 : top, 3'h0, depth};
		default: begin end
	endcase
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
