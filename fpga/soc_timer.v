// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The RP2350's TIMER0, at its address, and the generator of its microsecond in the
// TICKS block, so that Escapement's port to the RP2350 runs its kernel's time on it
// unchanged:
//
//   0x400b0000 TIMER0
//     0x08 TIMEHR    the high word, as latched by the last read of TIMELR
//     0x0c TIMELR    the low word; latches the high one
//     0x10-0x1c ALARM0 to ALARM3, a write arms the alarm
//     0x20 ARMED     3:0, write 1 to disarm
//     0x24 TIMERAWH, 0x28 TIMERAWL, the time without the latch
//     0x2c DBGPAUSE  2 DBG1, 1 DBG0: the time stops while that core is halted; 0x6 at
//                    reset
//     0x3c INTR      3:0, an alarm fired, write 1 to clear
//     0x40 INTE, 0x44 INTF, 0x48 INTS = (INTR | INTF) & INTE
//   0x40108000 TICKS, its TIMER0 generator only
//     0x18 TIMER0_CTRL    0 ENABLE; 1 RUNNING, read only
//     0x1c TIMER0_CYCLES  8:0, the cycles of a tick
//     0x20 TIMER0_COUNT   8:0, read only, the cycles left in this one
//
// An alarm fires when the low word of the time equals it, once a tick, and disarms
// itself (RP2350 datasheet, 12.8); irq[n] is INTS bit n, TIMER0_IRQ_n, the IRQ n of the
// core. TIMEHW and TIMELW, PAUSE, LOCKED and SOURCE are not here, their writes dropped:
// Escapement does not use them. The SoC's clock is 12.5 MHz: with HALF, a TIMER0_CYCLES
// of 12, what software writes for the RP2350's 12 MHz reference, gives ticks of 12 and
// 13 cycles in turn, a microsecond on average, each within half a cycle of it; any
// other value, soc_sim's --tick-cycles, its cycles exactly; the watchdog's, 12 cycles,
// gives 0.96 us. An alarm's INTR bit set in the cycle its write of 1 clears it stays
// set: the interrupt is not lost.
//
// Each block takes the RP2350's atomic aliases, as soc_chip. AHB-Lite slave, zero wait
// states; hsel covers both blocks, 0x400b0000 and 0x40108000, 16 KiB each. TICKS is
// shared with soc_watchdog, which answers its own offsets: both read 0 elsewhere.

`default_nettype none

module soc_timer #(
	parameter HALF = 1   // 12 cycles a tick at 12.5 MHz: half a cycle more
) (
	input  wire        clk,
	input  wire        rst_n,

	input  wire        hsel,
	input  wire [31:0] haddr,
	input  wire        hwrite,
	input  wire [1:0]  htrans,
	input  wire        hready,
	input  wire [31:0] hwdata,
	output wire        hready_resp,
	output wire        hresp,
	output reg  [31:0] hrdata,

	input  wire        halted,    // core 0, by the debugger
	input  wire        halted1,   // core 1
	output wire [3:0]  irq
);

assign hready_resp = 1'b1;
assign hresp = 1'b0;

reg        dp_valid;
reg        dp_write;
reg        dp_ticks;
reg [13:0] dp_addr;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		dp_valid <= 1'b0;
		dp_write <= 1'b0;
		dp_ticks <= 1'b0;
		dp_addr <= 14'h0;
	end else if (hready) begin
		dp_valid <= hsel && htrans[1];
		dp_write <= hwrite;
		dp_ticks <= haddr[20];   // 0x40108000; 0x400b0000 has it clear
		dp_addr <= haddr[13:0];
	end
end

wire [1:0]  alias = dp_addr[13:12];
wire [11:0] reg_off = dp_addr[11:0];

wire is_timehr  = !dp_ticks && reg_off == 12'h008;
wire is_timelr  = !dp_ticks && reg_off == 12'h00c;
wire is_alarm   = !dp_ticks && reg_off[11:4] == 8'h01;
wire [1:0] alarm_n = reg_off[3:2];
wire is_armed   = !dp_ticks && reg_off == 12'h020;
wire is_rawh    = !dp_ticks && reg_off == 12'h024;
wire is_rawl    = !dp_ticks && reg_off == 12'h028;
wire is_dbg     = !dp_ticks && reg_off == 12'h02c;
wire is_intr    = !dp_ticks && reg_off == 12'h03c;
wire is_inte    = !dp_ticks && reg_off == 12'h040;
wire is_intf    = !dp_ticks && reg_off == 12'h044;
wire is_ints    = !dp_ticks && reg_off == 12'h048;
wire is_tctrl   = dp_ticks && reg_off == 12'h018;
wire is_cycles  = dp_ticks && reg_off == 12'h01c;
wire is_count   = dp_ticks && reg_off == 12'h020;

// HREADY too: a data phase stretched by another slave or master acts once, at its end.
wire wen = dp_valid && dp_write && hready;
wire ren = dp_valid && !dp_write && hready;

function [31:0] aliased(input [31:0] old, input [31:0] value, input [1:0] how);
	case (how)
		2'd1:    aliased = old ^ value;
		2'd2:    aliased = old | value;
		2'd3:    aliased = old & ~value;
		default: aliased = value;
	endcase
endfunction

reg        ticks_en;
reg [8:0]  cycles;
reg [8:0]  count;
reg        half;
reg [63:0] now;
reg [31:0] latch;
reg [31:0] alarm [0:3];
reg [3:0]  armed;
reg [1:0]  dbgpause;
reg [3:0]  intr;
reg [3:0]  inte;
reg [3:0]  intf;

// The microsecond: a tick each time count, reloaded from cycles, and a cycle more every
// other time with HALF and 12, gets down to 1. DBG0 holds the time while core 0 is
// halted, DBG1 while core 1 is.
wire tick = ticks_en && cycles != 9'd0 && count <= 9'd1 &&
            !(dbgpause[0] && halted) && !(dbgpause[1] && halted1);

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		ticks_en <= 1'b0;
		cycles <= 9'd0;
		count <= 9'd0;
		half <= 1'b0;
	end else begin
		if (wen && is_tctrl)
			ticks_en <= aliased({31'h0, ticks_en}, hwdata, alias) & 1'b1;
		if (wen && is_cycles)
			cycles <= aliased({23'h0, cycles}, hwdata, alias) & 9'h1ff;
		if (!ticks_en)
			count <= 9'd0;
		else if (count <= 9'd1) begin
			count <= cycles + {8'h0, half};
			half <= HALF && cycles == 9'd12 && !half;
		end else
			count <= count - 9'd1;
	end
end

wire [31:0] alarm_old = alarm[alarm_n];
wire [3:0]  fired = {4{tick}} & armed & {
	alarm[3] == now[31:0] + 32'd1, alarm[2] == now[31:0] + 32'd1,
	alarm[1] == now[31:0] + 32'd1, alarm[0] == now[31:0] + 32'd1};

integer n;
always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		now <= 64'h0;
		latch <= 32'h0;
		armed <= 4'h0;
		dbgpause <= 2'b11;
		intr <= 4'h0;
		inte <= 4'h0;
		intf <= 4'h0;
		for (n = 0; n < 4; n = n + 1)
			alarm[n] <= 32'h0;
	end else begin
		if (tick)
			now <= now + 64'd1;
		if (ren && is_timelr)
			latch <= now[63:32];
		// An alarm written in the cycle it would fire is armed for the next match.
		armed <= (armed & ~fired
			& ~(wen && is_armed ? hwdata[3:0] : 4'h0))
			| (wen && is_alarm ? 4'h1 << alarm_n : 4'h0);
		if (wen && is_alarm)
			alarm[alarm_n] <= aliased(alarm_old, hwdata, alias);
		if (wen && is_dbg)
			dbgpause <= aliased({29'h0, dbgpause, 1'b0}, hwdata, alias) >> 1;
		intr <= intr & ~(wen && is_intr ? hwdata[3:0] : 4'h0) | fired;
		if (wen && is_inte)
			inte <= aliased({28'h0, inte}, hwdata, alias) & 4'hf;
		if (wen && is_intf)
			intf <= aliased({28'h0, intf}, hwdata, alias) & 4'hf;
	end
end

wire [3:0] ints = (intr | intf) & inte;
assign irq = ints;

always @ (*) begin
	hrdata = 32'h0;
	if (ren) begin
		if (is_timehr)
			hrdata = latch;
		else if (is_timelr || is_rawl)
			hrdata = now[31:0];
		else if (is_rawh)
			hrdata = now[63:32];
		else if (is_alarm)
			hrdata = alarm_old;
		else if (is_armed)
			hrdata = {28'h0, armed};
		else if (is_dbg)
			hrdata = {29'h0, dbgpause, 1'b0};
		else if (is_intr)
			hrdata = {28'h0, intr};
		else if (is_inte)
			hrdata = {28'h0, inte};
		else if (is_intf)
			hrdata = {28'h0, intf};
		else if (is_ints)
			hrdata = {28'h0, ints};
		else if (is_tctrl)
			hrdata = {30'h0, ticks_en, ticks_en};
		else if (is_cycles)
			hrdata = {23'h0, cycles};
		else if (is_count)
			hrdata = {23'h0, count};
	end
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
