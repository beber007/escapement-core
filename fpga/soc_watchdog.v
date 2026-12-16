// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The RP2350's watchdog, at its address, and the generator of its microsecond in the
// TICKS block, so that software arms it as on a Pico 2:
//
//   0x400d8000 WATCHDOG
//     0x00 CTRL     31 TRIGGER, write 1 to reset at once; 30 ENABLE; 26:24 PAUSE_DBG1,
//                   PAUSE_DBG0, PAUSE_JTAG, set at reset; 23:0 TIME, read only, the
//                   microseconds left
//     0x04 LOAD     write: TIME, 24 bits
//     0x08 REASON   read only: 1 FORCE, the last reset was TRIGGER's; 0 TIMER, TIME's
//     0x0c-0x28     SCRATCH0 to SCRATCH7
//   0x40108000 TICKS, its watchdog's generator only
//     0x30 WATCHDOG_CTRL    0 ENABLE; 1 RUNNING, read only
//     0x34 WATCHDOG_CYCLES  8:0, the cycles of a tick
//     0x38 WATCHDOG_COUNT   8:0, read only, the cycles left in this one
//
// TIME counts down once a tick, while ENABLE is set and no pause holds it; at 0 the
// watchdog fires: reset_req goes high for a cycle, REASON says why, and ENABLE is
// cleared, so that an image that starts again is not reset before it arms the watchdog
// itself. PAUSE_DBG0 holds TIME while core 0 is halted by the debugger (halted),
// PAUSE_DBG1 while core 1 is (halted1); PAUSE_JTAG is kept and does nothing, as the
// debug module has no access to the bus. The SoC's clock is 12.5 MHz: 12 cycles a tick
// give 0.96 us, and TIME runs out 4 % early.
//
// Its own reset, rst_n, must not be the one it requests: REASON and SCRATCH0 to 7 keep
// their values across it, for the image that starts again. SCRATCH0 to 7 have no reset
// at all, unlike the RP2350's, so that they fit in LUT RAM.
//
// Each block takes the RP2350's atomic aliases, as soc_chip. AHB-Lite slave, zero wait
// states; hsel covers both blocks, 0x400d8000 and 0x40108000, 16 KiB each.

`default_nettype none

module soc_watchdog (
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
	output reg         reset_req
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
		dp_ticks <= haddr[20];   // 0x40108000; 0x400d8000 has it clear
		dp_addr <= haddr[13:0];
	end
end

wire [1:0]  alias = dp_addr[13:12];
wire [11:0] reg_off = dp_addr[11:0];

wire is_ctrl    = !dp_ticks && reg_off == 12'h000;
wire is_load    = !dp_ticks && reg_off == 12'h004;
wire is_reason  = !dp_ticks && reg_off == 12'h008;
wire is_scratch = !dp_ticks && reg_off >= 12'h00c && reg_off <= 12'h028 && reg_off[1:0] == 2'b00;
wire [2:0] scratch_n = reg_off[4:2] - 3'd3;
wire is_tctrl   = dp_ticks && reg_off == 12'h030;
wire is_cycles  = dp_ticks && reg_off == 12'h034;
wire is_count   = dp_ticks && reg_off == 12'h038;

// Not in the cycle of a reset it requests: the write's data would be a core's in reset.
wire wen = dp_valid && dp_write && hready && !reset_req;

function [31:0] aliased(input [31:0] old, input [31:0] value, input [1:0] how);
	case (how)
		2'd1:    aliased = old ^ value;
		2'd2:    aliased = old | value;
		2'd3:    aliased = old & ~value;
		default: aliased = value;
	endcase
endfunction

reg        enable;
reg [2:0]  pause;
reg [23:0] time_left;
reg [1:0]  reason;
reg [31:0] scratch [0:7];
reg        ticks_en;
reg [8:0]  cycles;
reg [8:0]  count;

wire [31:0] ctrl = {1'b0, enable, 3'b000, pause, time_left};
wire [31:0] ctrl_new = aliased(ctrl, hwdata, alias);
wire        trigger = wen && is_ctrl && ctrl_new[31];

// The microsecond: a tick each time count, reloaded from cycles, gets down to 1.
wire tick = ticks_en && cycles != 9'd0 && count <= 9'd1;
wire held = pause[1] && halted || pause[2] && halted1;
wire fire = enable && !held && time_left == 24'd0;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		ticks_en <= 1'b0;
		cycles <= 9'd0;
		count <= 9'd0;
	end else begin
		if (wen && is_tctrl)
			ticks_en <= aliased({31'h0, ticks_en}, hwdata, alias) & 1'b1;
		if (wen && is_cycles)
			cycles <= aliased({23'h0, cycles}, hwdata, alias) & 9'h1ff;
		if (!ticks_en)
			count <= 9'd0;
		else if (count <= 9'd1)
			count <= cycles;
		else
			count <= count - 9'd1;
	end
end

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		enable <= 1'b0;
		pause <= 3'b111;
		time_left <= 24'h0;
		reason <= 2'b00;
		reset_req <= 1'b0;
	end else begin
		reset_req <= 1'b0;
		if (wen && is_ctrl) begin
			enable <= ctrl_new[30];
			pause <= ctrl_new[26:24];
		end
		if (wen && is_load)
			time_left <= aliased(32'h0, hwdata, alias) & 24'hffffff;
		else if (tick && enable && !held && time_left != 24'd0)
			time_left <= time_left - 24'd1;
		if (trigger || fire) begin
			reset_req <= 1'b1;
			enable <= 1'b0;
			reason <= trigger ? 2'b10 : 2'b01;
		end
	end
end

always @ (posedge clk)
	if (wen && is_scratch)
		scratch[scratch_n] <= aliased(scratch[scratch_n], hwdata, alias);

always @ (*) begin
	hrdata = 32'h0;
	if (dp_valid && !dp_write) begin
		if (is_ctrl)
			hrdata = ctrl;
		else if (is_reason)
			hrdata = {30'h0, reason};
		else if (is_scratch)
			hrdata = scratch[scratch_n];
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
