// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// A microsecond of the RP2350's TICKS block, for TIMER0 (soc_timer) and the watchdog
// (soc_watchdog): a tick each time count, reloaded from cycles, gets down to 1.
//
// Software writes cycles from the RP2350's reference clock, 12 for its 12 MHz. 12 is
// taken here as "a microsecond" of the SoC's own clock, KHZ: KHZ / 1000 cycles, and
// one more each time the thousandths left over add up to a whole cycle, so that the
// ticks are a microsecond on average, each within a cycle of it; at 18.75 MHz, 18 and 19
// in turn. Any other value is its cycles exactly, as soc_sim's --tick-cycles sets.

`default_nettype none

module soc_ticks #(
	parameter KHZ = 12500
) (
	input  wire       clk,
	input  wire       rst_n,
	input  wire       en,
	input  wire [8:0] cycles,
	output reg  [8:0] count,
	output wire       wrap      // a tick's last cycle, en and cycles not 0
);

localparam [8:0] WHOLE = KHZ / 1000;
localparam [9:0] PART  = KHZ % 1000;

reg  [9:0]  acc;
wire [10:0] next  = acc + PART;     // up to 1998: 11 bits
wire        carry = next >= 11'd1000;

assign wrap = en && cycles != 9'd0 && count <= 9'd1;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		count <= 9'd0;
		acc <= 10'd0;
	end else if (!en) begin
		count <= 9'd0;
	end else if (count <= 9'd1) begin
		if (cycles == 9'd12) begin
			count <= WHOLE + {8'h0, carry};
			acc <= carry ? next - 11'd1000 : next;
		end else begin
			count <= cycles;
		end
	end else begin
		count <= count - 9'd1;
	end
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
