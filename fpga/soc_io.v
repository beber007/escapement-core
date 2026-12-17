// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The RP2350's IO_BANK0, at its address, for GPIO 0 to 31: each pin's function, and its
// interrupts on core 0's IO_IRQ_BANK0, as much as the pico-sdk's gpio_set_function,
// gpio_set_irq_enabled and gpio_acknowledge_irq use. Neither Escapement nor Escapement
// Forth takes a pin's interrupt today; they write FUNCSEL only.
//
//   0x40028000 IO_BANK0
//     0x000 + 8n GPIOn_STATUS  read only: 9 OUTTOPAD, what the SoC drives; 17
//                              INFROMPAD, the pin's level; 26 IRQTOPROC, one of its
//                              four events enabled and raised
//     0x004 + 8n GPIOn_CTRL    4:0 FUNCSEL, 0x1f at reset. 4 gives the pin to its PWM
//                              channel (pwm_sel); any other leaves it to SIO, the
//                              SoC's other pins being fixed (soc.v)
//     0x230-0x23c INTR0 to 3   four bits a pin, pin n in INTR(n / 8) from bit 4 (n
//                              mod 8): LEVEL_LOW and LEVEL_HIGH, the level now, read
//                              only; EDGE_LOW and EDGE_HIGH, kept until 1 is written
//     0x248-0x254 PROC0_INTE0 to 3
//     0x260-0x26c PROC0_INTF0 to 3
//     0x278-0x284 PROC0_INTS0 to 3, (INTR | INTF) & INTE; irq is their OR
//
// pins_in is what SIO's GPIO_IN reads, from soc_sio's two registers, so the two never
// disagree; an edge is a change of it between two cycles. Nothing debounces it: a
// button gives several edges. A pin the SoC drives reads what it drives, so software
// raises an edge on any of the 32 by driving it. An edge that comes in the cycle a
// write clears its bit stays set. No edge is kept in the first three cycles after
// reset, while pins_in and the level before fill: a pin high at reset is no rising
// edge.
//
// PINS is the pins the board has, a bit each. Any other keeps nothing: its FUNCSEL
// reads 0x1f, no function, and its four bits of INTR, INTE, INTF and INTS read 0.
//
// Left out, reading 0, their writes dropped: GPIOn_CTRL's overrides and STATUS's
// OETOPAD; PROC1's registers, core 1 having no external interrupt here; the
// IRQSUMMARY and DORMANT_WAKE registers; GPIO 32 to 47. RESETS does not hold the block:
// it answers at once, as before it had interrupts.
//
// The RP2350's atomic aliases, as soc_chip. AHB-Lite slave, zero wait states; hsel
// covers the block's 16 KiB.

`default_nettype none

module soc_io #(
	parameter PINS = 32'hffffffff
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

	input  wire [31:0] pins_in,   // the pads' levels, synchronised (soc_sio)
	input  wire [31:0] pad_out,   // what the SoC drives on them
	output wire [31:0] pwm_sel,   // FUNCSEL is PWM
	output wire        irq
);

assign hready_resp = 1'b1;
assign hresp = 1'b0;

localparam FUNCSEL_PWM  = 5'h04;
localparam FUNCSEL_NULL = 5'h1f;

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

wire       is_gpio   = word[9:6] == 4'h0;          // 0x000 to 0x0fc
wire [4:0] pin       = word[5:1];
wire       is_ctrl   = is_gpio && word[0];
wire       is_status = is_gpio && !word[0];
wire       is_intr   = word[9:2] == 8'h23;         // 0x230
wire       is_inte   = word >= 10'h092 && word <= 10'h095;   // 0x248
wire       is_intf   = word[9:2] == 8'h26;         // 0x260
wire       is_ints   = word >= 10'h09e && word <= 10'h0a1;   // 0x278
wire [1:0] bank      = is_inte || is_ints ? word[1:0] - 2'd2 : word[1:0];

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

// ----------------------------------------------------------------------------
// The functions, for each pin of PINS

wire [159:0] funcsel;
wire [4:0]   funcsel_old = funcsel[5 * pin +: 5];

genvar g;
generate
for (g = 0; g < 32; g = g + 1) begin: func
	if (PINS >> g & 1) begin: built
		reg  [4:0]  sel;
		wire [31:0] sel_new = aliased({27'h0, sel}, hwdata, alias);
		always @ (posedge clk or negedge rst_n) begin
			if (!rst_n)
				sel <= FUNCSEL_NULL;
			else if (wen && is_ctrl && pin == g)
				sel <= sel_new[4:0];
		end
		assign funcsel[5 * g +: 5] = sel;
	end else begin: none
		assign funcsel[5 * g +: 5] = FUNCSEL_NULL;
	end
	assign pwm_sel[g] = funcsel[5 * g +: 5] == FUNCSEL_PWM;
end
endgenerate

// ----------------------------------------------------------------------------
// The interrupts, for each pin of PINS

reg  [1:0]   settle;
wire         settled = settle == 2'd3;
wire [127:0] intr, inte, intf;
wire [127:0] ints = (intr | intf) & inte;
wire [31:0]  to_proc;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n)
		settle <= 2'd0;
	else if (!settled)
		settle <= settle + 2'd1;
end

generate
for (g = 0; g < 32; g = g + 1) begin: events
	if (PINS >> g & 1) begin: built
		// The pin's four bits of its bank's registers, as a write gives them.
		wire       mine = wen && bank == g / 8;
		wire [3:0] given = hwdata[4 * (g % 8) +: 4];
		reg  [3:0] enabled, forced;
		reg        before, edge_low, edge_high;
		wire [31:0] enabled_new = aliased({28'h0, enabled}, {28'h0, given}, alias);
		wire [31:0] forced_new = aliased({28'h0, forced}, {28'h0, given}, alias);

		always @ (posedge clk or negedge rst_n) begin
			if (!rst_n) begin
				enabled <= 4'h0;
				forced <= 4'h0;
				before <= 1'b0;
				edge_low <= 1'b0;
				edge_high <= 1'b0;
			end else begin
				before <= pins_in[g];
				edge_low <= edge_low && !(mine && is_intr && given[2]) ||
				            settled && !pins_in[g] && before;
				edge_high <= edge_high && !(mine && is_intr && given[3]) ||
				             settled && pins_in[g] && !before;
				if (mine && is_inte)
					enabled <= enabled_new[3:0];
				if (mine && is_intf)
					forced <= forced_new[3:0];
			end
		end

		assign intr[4 * g +: 4] = {edge_high, edge_low, pins_in[g], !pins_in[g]};
		assign inte[4 * g +: 4] = enabled;
		assign intf[4 * g +: 4] = forced;
	end else begin: none
		assign intr[4 * g +: 4] = 4'h0;
		assign inte[4 * g +: 4] = 4'h0;
		assign intf[4 * g +: 4] = 4'h0;
	end
	assign to_proc[g] = |ints[4 * g +: 4];
end
endgenerate

assign irq = |ints;

always @ (*) begin
	hrdata = 32'h0;
	if (ren) begin
		if (is_status)
			hrdata = {5'h0, to_proc[pin], 8'h0, pins_in[pin], 7'h0, pad_out[pin], 9'h0};
		else if (is_ctrl)
			hrdata = {27'h0, funcsel_old};
		else if (is_intr)
			hrdata = intr[32 * bank +: 32];
		else if (is_inte)
			hrdata = inte[32 * bank +: 32];
		else if (is_intf)
			hrdata = intf[32 * bank +: 32];
		else if (is_ints)
			hrdata = ints[32 * bank +: 32];
	end
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
