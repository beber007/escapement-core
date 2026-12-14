// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The registers of the RP2350's SIO that Escapement's port reaches on one core, at
// their addresses (RP2350 datasheet, 3.1.11):
//
//   0xd0000000 SIO
//     0x000 CPUID          0, the one core
//     0x004 GPIO_IN        0: the SoC's pins are outputs only
//     0x010 GPIO_OUT       GPIO 0 to 31, with OUT_SET (0x018), OUT_CLR (0x020) and
//                          OUT_XOR (0x028)
//     0x030 GPIO_OE        the same, with OE_SET (0x038), OE_CLR (0x040) and
//                          OE_XOR (0x048)
//     0x050 FIFO_ST        RDY: the FIFO to core 1 takes a word; VLD clear, nothing
//                          comes from core 1
//     0x054 FIFO_WR        dropped: there is no core 1 to read it
//     0x058 FIFO_RD        0
//     0x1a0 RISCV_SOFTIRQ  a write sets bit n, core n's MIP.MSIP, for bit n of the
//                          value, and clears it for bit 8 + n; a set wins. Reads both
//                          halves, as sim/rp2350's tb does
//
// gpio is GPIO_OUT where GPIO_OE is set, 0 elsewhere: the pins IO_BANK0 would give
// SIO, whatever FUNCSEL says. soft_irq is core 0's MSIP. Bit 1, core 1's, is kept for
// the dual core to come. SIO has no atomic aliases. AHB-Lite slave, zero wait states;
// hsel covers 0xd0000000 to 0xdfffffff, the 4 KiB at its base mirrored throughout.

`default_nettype none

module soc_sio (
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

	output wire [31:0] gpio,
	output wire        soft_irq
);

assign hready_resp = 1'b1;
assign hresp = 1'b0;

reg        dp_valid;
reg        dp_write;
reg [11:0] dp_addr;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		dp_valid <= 1'b0;
		dp_write <= 1'b0;
		dp_addr <= 12'h0;
	end else if (hready) begin
		dp_valid <= hsel && htrans[1];
		dp_write <= hwrite;
		dp_addr <= haddr[11:0];
	end
end

wire is_fifo_st = dp_addr == 12'h050;
// GPIO_OUT and GPIO_OE, each with its SET, CLR and XOR at +8, +0x10 and +0x18.
wire is_out     = dp_addr == 12'h010 || dp_addr == 12'h018 || dp_addr == 12'h020 ||
                  dp_addr == 12'h028;
wire is_oe      = dp_addr == 12'h030 || dp_addr == 12'h038 || dp_addr == 12'h040 ||
                  dp_addr == 12'h048;
wire [11:0] rel = dp_addr - (is_out ? 12'h010 : 12'h030);
wire [1:0] how  = rel[4:3];       // 0 the register, 1 SET, 2 CLR, 3 XOR
wire is_softirq = dp_addr == 12'h1a0;

reg [1:0]  softirq;
reg [31:0] out;
reg [31:0] oe;

function [31:0] apply(input [31:0] old, input [31:0] value, input [1:0] op);
	case (op)
		2'd1:    apply = old | value;
		2'd2:    apply = old & ~value;
		2'd3:    apply = old ^ value;
		default: apply = value;
	endcase
endfunction

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		out <= 32'h0;
		oe <= 32'h0;
	end else if (dp_valid && dp_write) begin
		if (is_out)
			out <= apply(out, hwdata, how);
		if (is_oe)
			oe <= apply(oe, hwdata, how);
	end
end

assign gpio = out & oe;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n)
		softirq <= 2'b00;
	else if (dp_valid && dp_write && is_softirq)
		softirq <= (softirq & ~hwdata[9:8]) | hwdata[1:0];
end

assign soft_irq = softirq[0];

always @ (*) begin
	hrdata = 32'h0;
	if (dp_valid && !dp_write) begin
		if (is_fifo_st)
			hrdata = 32'h2;
		else if (is_out && how == 2'd0)
			hrdata = out;
		else if (is_oe && how == 2'd0)
			hrdata = oe;
		else if (is_softirq)
			hrdata = {22'h0, softirq, 6'h0, softirq};
	end
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
