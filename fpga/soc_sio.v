// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The registers of the RP2350's SIO that Escapement's port reaches, at their addresses
// (RP2350 datasheet, 3.1), with a port for each core: SIO is a slave of each core's
// data port, which never waits for the other.
//
//   0xd0000000 SIO
//     0x000 CPUID          the core that reads it, 0 or 1
//     0x004 GPIO_IN        the pins' levels, two cycles late (below)
//     0x010 GPIO_OUT       GPIO 0 to 31, with OUT_SET (0x018), OUT_CLR (0x020) and
//                          OUT_XOR (0x028)
//     0x030 GPIO_OE        the same, with OE_SET (0x038), OE_CLR (0x040) and
//                          OE_XOR (0x048)
//     0x050 FIFO_ST        0 VLD, a word from the other core; 1 RDY, room for one to
//                          it; 2 WOF, a write to a full FIFO; 3 ROE, a read of an empty
//                          one. A write clears WOF and ROE
//     0x054 FIFO_WR        to the other core; dropped when full, setting WOF
//     0x058 FIFO_RD        from the other core; 0 when empty, setting ROE
//     0x1a0 RISCV_SOFTIRQ  a write sets bit n, core n's MIP.MSIP, for bit n of the
//                          value, and clears it for bit 8 + n; a set wins. Reads both
//                          halves, as sim/rp2350's tb does
//
// Each FIFO, one each way, holds 4 words, as the RP2350's. A FIFO write does not wake
// the other core: Escapement's port follows each with h3.unblock, its SEV, as the
// RP2350 needs.
//
// The GPIO and RISCV_SOFTIRQ are shared: written by both cores in one cycle, core 0's
// write applies first, then core 1's. gpio is GPIO_OUT where GPIO_OE is set, 0
// elsewhere: what SIO drives on the pins IO_BANK0 gives it (soc.v). soft_irq[n] is
// core n's MSIP.
//
// GPIO_IN reads pins, the pads' levels: what the board brings in ORed with what the SoC
// drives (soc.v), so that a pin driven reads what it drives, as on a chip's pad. pins is
// not of this clock, so it goes through two registers first; pins_in is their output,
// for IO_BANK0's interrupts (soc_io.v). Nothing debounces it: a button's bounces are
// software's.
//
// SIO has no atomic aliases. AHB-Lite slave on each port, zero wait states; hsel covers
// 0xd0000000 to 0xdfffffff, the 4 KiB at its base mirrored throughout.

`default_nettype none

module soc_sio (
	input  wire        clk,
	input  wire        rst_n,

	input  wire        hsel0,
	input  wire [31:0] haddr0,
	input  wire        hwrite0,
	input  wire [1:0]  htrans0,
	input  wire        hready0,
	input  wire [31:0] hwdata0,
	output reg  [31:0] hrdata0,

	input  wire        hsel1,
	input  wire [31:0] haddr1,
	input  wire        hwrite1,
	input  wire [1:0]  htrans1,
	input  wire        hready1,
	input  wire [31:0] hwdata1,
	output reg  [31:0] hrdata1,

	input  wire [31:0] pins,
	output wire [31:0] pins_in,
	output wire [31:0] gpio,
	output wire [1:0]  soft_irq
);

// Each port's data phase.
reg        dv0, dw0, dv1, dw1;
reg [11:0] da0, da1;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		dv0 <= 1'b0; dw0 <= 1'b0; da0 <= 12'h0;
		dv1 <= 1'b0; dw1 <= 1'b0; da1 <= 12'h0;
	end else begin
		if (hready0) begin
			dv0 <= hsel0 && htrans0[1];
			dw0 <= hwrite0;
			da0 <= haddr0[11:0];
		end
		if (hready1) begin
			dv1 <= hsel1 && htrans1[1];
			dw1 <= hwrite1;
			da1 <= haddr1[11:0];
		end
	end
end

// HREADY too: a data phase stretched by another slave acts once, at its end.
wire wen0 = dv0 && dw0 && hready0, wen1 = dv1 && dw1 && hready1;
wire ren0 = dv0 && !dw0 && hready0, ren1 = dv1 && !dw1 && hready1;

// GPIO_OUT and GPIO_OE, each with its SET, CLR and XOR at +8, +0x10 and +0x18.
wire out0 = da0 == 12'h010 || da0 == 12'h018 || da0 == 12'h020 || da0 == 12'h028;
wire out1 = da1 == 12'h010 || da1 == 12'h018 || da1 == 12'h020 || da1 == 12'h028;
wire oe0  = da0 == 12'h030 || da0 == 12'h038 || da0 == 12'h040 || da0 == 12'h048;
wire oe1  = da1 == 12'h030 || da1 == 12'h038 || da1 == 12'h040 || da1 == 12'h048;
wire [11:0] rel0 = da0 - (oe0 ? 12'h030 : 12'h010);
wire [11:0] rel1 = da1 - (oe1 ? 12'h030 : 12'h010);
wire [1:0]  how0 = rel0[4:3];     // 0 the register, 1 SET, 2 CLR, 3 XOR
wire [1:0]  how1 = rel1[4:3];

function [31:0] apply(input [31:0] old, input [31:0] value, input [1:0] op);
	case (op)
		2'd1:    apply = old | value;
		2'd2:    apply = old & ~value;
		2'd3:    apply = old ^ value;
		default: apply = value;
	endcase
endfunction

reg [31:0] out, oe;
reg [1:0]  softirq;

wire [31:0] out_a  = wen0 && out0 ? apply(out, hwdata0, how0) : out;
wire [31:0] out_b  = wen1 && out1 ? apply(out_a, hwdata1, how1) : out_a;
wire [31:0] oe_a   = wen0 && oe0 ? apply(oe, hwdata0, how0) : oe;
wire [31:0] oe_b   = wen1 && oe1 ? apply(oe_a, hwdata1, how1) : oe_a;
wire [1:0]  sirq_a = wen0 && da0 == 12'h1a0 ? (softirq & ~hwdata0[9:8]) | hwdata0[1:0] :
                     softirq;
wire [1:0]  sirq_b = wen1 && da1 == 12'h1a0 ? (sirq_a & ~hwdata1[9:8]) | hwdata1[1:0] :
                     sirq_a;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		out <= 32'h0;
		oe <= 32'h0;
		softirq <= 2'b00;
	end else begin
		out <= out_b;
		oe <= oe_b;
		softirq <= sirq_b;
	end
end

assign gpio = out & oe;

reg [31:0] pins_meta, pins_q;
always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		pins_meta <= 32'h0;
		pins_q <= 32'h0;
	end else begin
		pins_meta <= pins;
		pins_q <= pins_meta;
	end
end
assign pins_in = pins_q;
assign soft_irq = softirq;

// The FIFOs: fifo_a carries core 0's words to core 1, fifo_b core 1's to core 0.
reg [31:0] fifo_a [0:3];
reg [31:0] fifo_b [0:3];
reg [1:0]  rp_a, rp_b;
reg [2:0]  n_a, n_b;
reg        wof0, roe0, wof1, roe1;

wire push0 = wen0 && da0 == 12'h054;
wire push1 = wen1 && da1 == 12'h054;
wire pop0  = ren0 && da0 == 12'h058;   // from fifo_b
wire pop1  = ren1 && da1 == 12'h058;   // from fifo_a
wire full_a = n_a == 3'd4, empty_a = n_a == 3'd0;
wire full_b = n_b == 3'd4, empty_b = n_b == 3'd0;
wire push_a = push0 && !full_a, pop_a = pop1 && !empty_a;
wire push_b = push1 && !full_b, pop_b = pop0 && !empty_b;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		rp_a <= 2'd0; n_a <= 3'd0;
		rp_b <= 2'd0; n_b <= 3'd0;
		wof0 <= 1'b0; roe0 <= 1'b0;
		wof1 <= 1'b0; roe1 <= 1'b0;
	end else begin
		n_a <= n_a + {2'b00, push_a} - {2'b00, pop_a};
		n_b <= n_b + {2'b00, push_b} - {2'b00, pop_b};
		if (pop_a)
			rp_a <= rp_a + 2'd1;
		if (pop_b)
			rp_b <= rp_b + 2'd1;
		if (wen0 && da0 == 12'h050) begin
			wof0 <= 1'b0;
			roe0 <= 1'b0;
		end else begin
			wof0 <= wof0 || push0 && full_a;
			roe0 <= roe0 || pop0 && empty_b;
		end
		if (wen1 && da1 == 12'h050) begin
			wof1 <= 1'b0;
			roe1 <= 1'b0;
		end else begin
			wof1 <= wof1 || push1 && full_b;
			roe1 <= roe1 || pop1 && empty_a;
		end
	end
end

always @ (posedge clk) begin
	if (push_a)
		fifo_a[rp_a + n_a[1:0]] <= hwdata0;
	if (push_b)
		fifo_b[rp_b + n_b[1:0]] <= hwdata1;
end

wire [31:0] head_a = fifo_a[rp_a];
wire [31:0] head_b = fifo_b[rp_b];

always @ (*) begin
	hrdata0 = 32'h0;
	if (ren0) begin
		case (da0)
			12'h000: hrdata0 = 32'h0;
			12'h004: hrdata0 = pins_in;
			12'h010: hrdata0 = out;
			12'h030: hrdata0 = oe;
			12'h050: hrdata0 = {28'h0, roe0, wof0, !full_a, !empty_b};
			12'h058: hrdata0 = empty_b ? 32'h0 : head_b;
			12'h1a0: hrdata0 = {22'h0, softirq, 6'h0, softirq};
			default: hrdata0 = 32'h0;
		endcase
	end
	hrdata1 = 32'h0;
	if (ren1) begin
		case (da1)
			12'h000: hrdata1 = 32'h1;
			12'h004: hrdata1 = pins_in;
			12'h010: hrdata1 = out;
			12'h030: hrdata1 = oe;
			12'h050: hrdata1 = {28'h0, roe1, wof1, !full_b, !empty_a};
			12'h058: hrdata1 = empty_a ? 32'h0 : head_a;
			12'h1a0: hrdata1 = {22'h0, softirq, 6'h0, softirq};
			default: hrdata1 = 32'h0;
		endcase
	end
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
