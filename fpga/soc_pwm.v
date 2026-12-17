// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The RP2350's PWM, at its address, as much of it as the pico-sdk's pwm_set_wrap,
// pwm_set_chan_level, pwm_set_clkdiv, pwm_set_enabled, pwm_set_output_polarity and
// pwm_set_irq_enabled use: free-running slices, each a 16-bit counter with its
// divider, its top and two outputs, A and B, and the interrupt of a wrap. Neither
// Escapement nor Escapement Forth uses it today.
//
//   0x400a8000 PWM, slice s at 0x14 * s
//     + 0x00 CSR   0 EN, the counter runs; 2 A_INV, 3 B_INV, an output inverted
//     + 0x04 DIV   11:4 INT, 3:0 FRAC, in sixteenths; 1.0 at reset; INT 0 is 256
//     + 0x08 CTR   the counter, which a write sets
//     + 0x0c CC    15:0 A, 31:16 B
//     + 0x10 TOP   0xffff at reset
//     0xf0 EN      the slices' EN bits, written together
//     0xf4 INTR    a bit a slice, set as it wraps; write 1 to clear
//     0xf8 IRQ0_INTE, 0xfc IRQ0_INTF, 0x100 IRQ0_INTS = (INTR | INTF) & INTE; irq is
//                  their OR, the RP2350's PWM_IRQ_WRAP_0
//
// The counter goes from 0 to TOP, then wraps to 0. Output A is high while CTR is below
// CC's A: never with 0, always above TOP; B the same. TOP and CC are double-buffered,
// as the RP2350's: written while the slice runs, they apply from the next wrap, so no
// period is cut short; written while it is stopped, at once. A stopped slice still
// compares, and drives its outputs. The outputs are registered, a cycle late, so a pin
// never glitches.
//
// The divider counts cycles of the RP2350's clk_sys at 150 MHz, as the I2C's counts do
// (soc_i2c.v): each of the SoC's cycles is WEIGHT of them, 8 at 18.75 MHz. A DIV of
// WEIGHT or more gives the period it gives on a Pico 2, each edge on a cycle of the
// SoC. Below WEIGHT the counter would have to count more than once a cycle: it counts
// every cycle instead, and the period is WEIGHT / DIV times a Pico 2's.
//
// SLICES is the slices built, a bit each of 0 to 7; the others, and the RP2350's 8 to
// 11, GPIO 32 to 47's, read 0 and drop writes. Left out, reading 0: phase-correct
// counting (CSR's PH_CORRECT), the B pin as an input (DIVMODE), PH_RET and PH_ADV, and
// the second interrupt's registers, IRQ1's.
//
// held is the block's bit of RESETS: while it is set the registers are at their reset
// values, read 0 and drop writes, as on the RP2350.
//
// The RP2350's atomic aliases, as soc_chip. AHB-Lite slave, zero wait states; hsel
// covers the block's 16 KiB.

`default_nettype none

module soc_pwm #(
	parameter WEIGHT = 8,
	parameter SLICES = 8'hff
) (
	input  wire        clk,
	input  wire        rst_n,
	input  wire        held,

	input  wire        hsel,
	input  wire [31:0] haddr,
	input  wire        hwrite,
	input  wire [1:0]  htrans,
	input  wire        hready,
	input  wire [31:0] hwdata,
	output wire        hready_resp,
	output wire        hresp,
	output reg  [31:0] hrdata,

	output wire [7:0]  a,
	output wire [7:0]  b,
	output wire        irq
);

assign hready_resp = 1'b1;
assign hresp = 1'b0;

localparam [13:0] WEIGHT16 = WEIGHT * 16;   // a cycle of the SoC, in DIV's sixteenths

reg        dp_valid;
reg        dp_write;
reg [13:0] dp_addr;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		dp_valid <= 1'b0;
		dp_write <= 1'b0;
		dp_addr <= 14'h0;
	end else if (hready) begin
		dp_valid <= hsel && htrans[1];
		dp_write <= hwrite;
		dp_addr <= haddr[13:0];
	end
end

wire [1:0] alias = dp_addr[13:12];
wire [9:0] word = dp_addr[11:2];

wire is_en   = word == 10'h03c;   // 0xf0
wire is_intr = word == 10'h03d;
wire is_inte = word == 10'h03e;
wire is_intf = word == 10'h03f;
wire is_ints = word == 10'h040;   // 0x100

// HREADY too: a data phase stretched by another slave or master acts once, at its end.
wire wen = dp_valid && dp_write && hready && !held;
wire ren = dp_valid && !dp_write && hready && !held;

function [31:0] aliased(input [31:0] old, input [31:0] value, input [1:0] how);
	case (how)
		2'd1:    aliased = old ^ value;
		2'd2:    aliased = old | value;
		2'd3:    aliased = old & ~value;
		default: aliased = value;
	endcase
endfunction

// The registers are reset on the clock, by the reset and by RESETS' bit alike: one
// reset input a flip-flop, where a reset of each kind would cost logic before each.
wire reset = !rst_n || held;

wire [7:0]  en;
wire [7:0]  wrapped;
wire [31:0] en_new = aliased({24'h0, en}, hwdata, alias);
wire [255:0] slice_rdata;

genvar s;
generate
for (s = 0; s < 8; s = s + 1) begin: slice
	if (SLICES >> s & 1) begin: built
		wire       mine = word >= 5 * s && word < 5 * s + 5;
		wire [9:0] which = word - 5 * s;
		wire is_csr = mine && which == 10'd0;
		wire is_div = mine && which == 10'd1;
		wire is_ctr = mine && which == 10'd2;
		wire is_cc  = mine && which == 10'd3;
		wire is_top = mine && which == 10'd4;

		reg        on, a_inv, b_inv;
		reg [11:0] div;
		reg [15:0] ctr;
		reg [31:0] cc, cc_now;      // as written, and as the outputs compare
		reg [15:0] top, top_now;
		reg [12:0] acc;             // sixteenths of a 150 MHz cycle toward the next count
		reg        a_q, b_q;

		wire [31:0] csr = {28'h0, b_inv, a_inv, 1'b0, on};
		wire [31:0] csr_new = aliased(csr, hwdata, alias);
		wire [31:0] div_new = aliased({20'h0, div}, hwdata, alias);
		wire [31:0] ctr_new = aliased({16'h0, ctr}, hwdata, alias);
		wire [31:0] cc_new  = aliased(cc, hwdata, alias);
		wire [31:0] top_new = aliased({16'h0, top}, hwdata, alias);

		// A count each time the cycles weighed reach DIV; every cycle when DIV is
		// no more than one of them.
		wire [12:0] div16 = {div[11:4] == 8'h0, div};
		wire [13:0] sum = {1'b0, acc} + WEIGHT16;
		wire        fast = {1'b0, div16} <= WEIGHT16;
		wire        count = on && (fast || sum >= {1'b0, div16});
		wire        wrap = count && ctr == top_now;

		always @ (posedge clk) begin
			if (reset) begin
				on <= 1'b0;
				a_inv <= 1'b0;
				b_inv <= 1'b0;
				div <= 12'h010;
				ctr <= 16'h0;
				cc <= 32'h0;
				cc_now <= 32'h0;
				top <= 16'hffff;
				top_now <= 16'hffff;
				acc <= 13'h0;
				a_q <= 1'b0;
				b_q <= 1'b0;
			end else begin
				if (wen && is_csr) begin
					on <= csr_new[0];
					a_inv <= csr_new[2];
					b_inv <= csr_new[3];
				end else if (wen && is_en) begin
					on <= en_new[s];
				end
				if (wen && is_div)
					div <= div_new[11:0];
				if (wen && is_cc)
					cc <= cc_new;
				if (wen && is_top)
					top <= top_new[15:0];
				if (!on || wrap) begin
					cc_now <= cc;
					top_now <= top;
				end
				if (on)
					acc <= fast ? 13'h0 : count ? sum - {1'b0, div16} : sum[12:0];
				if (wen && is_ctr)
					ctr <= ctr_new[15:0];
				else if (wrap)
					ctr <= 16'h0;
				else if (count)
					ctr <= ctr + 16'h1;
				a_q <= ctr < cc_now[15:0];
				b_q <= ctr < cc_now[31:16];
			end
		end

		assign en[s] = on;
		assign wrapped[s] = wrap;
		assign a[s] = a_q ^ a_inv;
		assign b[s] = b_q ^ b_inv;
		assign slice_rdata[32 * s +: 32] =
			is_csr ? csr :
			is_div ? {20'h0, div} :
			is_ctr ? {16'h0, ctr} :
			is_cc  ? cc :
			is_top ? {16'h0, top} : 32'h0;
	end else begin: none
		assign en[s] = 1'b0;
		assign wrapped[s] = 1'b0;
		assign a[s] = 1'b0;
		assign b[s] = 1'b0;
		assign slice_rdata[32 * s +: 32] = 32'h0;
	end
end
endgenerate

// ----------------------------------------------------------------------------
// The interrupt of a wrap

localparam [7:0] BUILT = SLICES;

reg  [7:0] intr, inte, intf;
wire [7:0] ints = (intr | intf) & inte;

always @ (posedge clk) begin
	if (reset) begin
		intr <= 8'h0;
		inte <= 8'h0;
		intf <= 8'h0;
	end else begin
		// A wrap in the cycle its bit is cleared keeps it set.
		intr <= intr & ~(wen && is_intr ? hwdata[7:0] : 8'h0) | wrapped;
		if (wen && is_inte)
			inte <= aliased({24'h0, inte}, hwdata, alias) & BUILT;
		if (wen && is_intf)
			intf <= aliased({24'h0, intf}, hwdata, alias) & BUILT;
	end
end

assign irq = |ints;

always @ (*) begin
	hrdata = 32'h0;
	if (ren) begin
		if (is_en)
			hrdata = {24'h0, en};
		else if (is_intr)
			hrdata = {24'h0, intr};
		else if (is_inte)
			hrdata = {24'h0, inte};
		else if (is_intf)
			hrdata = {24'h0, intf};
		else if (is_ints)
			hrdata = {24'h0, ints};
		else
			hrdata = slice_rdata[31:0] | slice_rdata[63:32] | slice_rdata[95:64] |
			         slice_rdata[127:96] | slice_rdata[159:128] | slice_rdata[191:160] |
			         slice_rdata[223:192] | slice_rdata[255:224];
	end
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
