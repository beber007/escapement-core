// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The registers of the RP2350 that Escapement Forth's examples/i2c.fs reaches besides the
// I2C controllers, at their addresses, so that it runs on the SoC unchanged:
//
//   0x40000000 SYSINFO CHIP_ID: an RP2350's part number, which i2c.fs tells the chip by
//   0x40020000 RESETS: RESET at 0x0, RESET_DONE at 0x8; bits 4 and 5 hold the I2C
//              controllers in reset (i2c_held), as on the RP2350, bit 16 the PWM
//              (pwm_held) and bit 18 SPI0 (spi_held), the other bits nothing
//   0x40038000 PADS_BANK0: written and read back, a word each; the SoC's pads are
//              the board's, so they do nothing
//
// IO_BANK0, at 0x40028000 in this range, is soc_io's: this block reads 0 there.
//
// and those Escapement's port to the RP2350 waits on as it sets its clocks up, so that
// it runs unchanged. The SoC has one clock, from the board's PLL (clock.mk): these change
// nothing, and say ready at once.
//
//   0x40010000 CLOCKS: its first 32 words written and read back, but CLK_REF_SELECTED
//              (0x38), 1 << CLK_REF_CTRL.SRC (0x30), and CLK_SYS_SELECTED (0x44),
//              1 << CLK_SYS_CTRL.SRC (0x3c)
//   0x40048000 XOSC: CTRL (0x00) and STARTUP (0x0c) written and read back; STATUS
//              (0x04) STABLE and ENABLED once CTRL.ENABLE is 0xfab
//   0x40050000 PLL_SYS: CS (0x00), PWR, FBDIV_INT and PRIM written and read back, CS
//              with LOCK set
//
// and the one register of the PSM that Escapement's OSLaunchCore1 uses:
//
//   0x40018000 PSM: FRCE_OFF (0x04), its bit 24, PROC1, alone kept; set, it holds
//              core 1 in reset (proc1_off). Set at reset, where the RP2350's is 0: its
//              core 1 waits in the bootrom and leaves the image no word in the FIFO.
//              Running its ROM at power on, the SoC's core 1 would push its 0 there,
//              and the launch, which resets core 1 and waits for that 0, would read
//              the stale one and see every echo a word late. Held in reset, core 1
//              starts when core 0 first launches it.
//
// Each block takes the RP2350's atomic aliases: its address plus 0x1000 XORs the value
// written into the register, plus 0x2000 sets its bits, plus 0x3000 clears them. Any
// other address of the range reads 0 and drops what is written.
//
// AHB-Lite slave, zero wait states; hsel covers 0x40000000 to 0x4007ffff, but for the
// UART at 0x40070000.

`default_nettype none

module soc_chip (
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

	output wire [1:0]  i2c_held,
	output wire        pwm_held,
	output wire        spi_held,
	output wire        proc1_off
);

assign hready_resp = 1'b1;
assign hresp = 1'b0;

localparam CHIP_ID   = 32'h00004927;   // part 0x0004, manufacturer 0x493 (Raspberry Pi)
localparam RESET_ALL = 32'h1fffffff;

reg        dp_valid;
reg        dp_write;
reg [18:0] dp_addr;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		dp_valid <= 1'b0;
		dp_write <= 1'b0;
		dp_addr <= 19'h0;
	end else if (hready) begin
		dp_valid <= hsel && htrans[1];
		dp_write <= hwrite;
		dp_addr <= haddr[18:0];
	end
end

wire [4:0]  block = dp_addr[18:14];     // 0x4000_0000 + block * 0x4000
wire [1:0]  alias = dp_addr[13:12];
wire [11:0] reg_off = dp_addr[11:0];

wire is_sysinfo = block == 5'h00 && dp_addr[13:0] == 14'h0;
wire is_reset   = block == 5'h08 && reg_off == 12'h000;
wire is_done    = block == 5'h08 && reg_off == 12'h008;
wire is_pads    = block == 5'h0e && reg_off[11:7] == 5'h0;
wire is_clocks  = block == 5'h04 && reg_off[11:7] == 5'h0;
wire is_ref_sel = block == 5'h04 && reg_off == 12'h038;
wire is_sys_sel = block == 5'h04 && reg_off == 12'h044;
wire is_xosc    = block == 5'h12 && (reg_off == 12'h000 || reg_off == 12'h00c);
wire is_xstatus = block == 5'h12 && reg_off == 12'h004;
wire is_pll     = block == 5'h14 && reg_off[11:4] == 8'h0;
wire is_frce    = block == 5'h06 && reg_off == 12'h004;

wire wen = dp_valid && dp_write && hready;   // once, at a stretched phase's end

function [31:0] aliased(input [31:0] old, input [31:0] value, input [1:0] how);
	case (how)
		2'd1:    aliased = old ^ value;
		2'd2:    aliased = old | value;
		2'd3:    aliased = old & ~value;
		default: aliased = value;
	endcase
endfunction

reg [31:0] reset;
reg [31:0] pads [0:31];
reg [31:0] clocks [0:31];
reg [31:0] xosc [0:3];
reg [31:0] pll [0:3];

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n)
		reset <= RESET_ALL;
	else if (wen && is_reset)
		reset <= aliased(reset, hwdata, alias) & RESET_ALL;
end

always @ (posedge clk) begin
	if (wen && is_pads)
		pads[reg_off[6:2]] <= aliased(pads[reg_off[6:2]], hwdata, alias);
	if (wen && is_clocks)
		clocks[reg_off[6:2]] <= aliased(clocks[reg_off[6:2]], hwdata, alias);
	if (wen && is_xosc)
		xosc[reg_off[3:2]] <= aliased(xosc[reg_off[3:2]], hwdata, alias);
	if (wen && is_pll)
		pll[reg_off[3:2]] <= aliased(pll[reg_off[3:2]], hwdata, alias);
end

wire [31:0] clk_ref_ctrl = clocks[12];   // 0x30
wire [31:0] clk_sys_ctrl = clocks[15];   // 0x3c
wire        xosc_on = xosc[0][23:12] == 12'hfab;

assign i2c_held = reset[5:4];
assign pwm_held = reset[16];
assign spi_held = reset[18];

reg frce_proc1;
always @ (posedge clk or negedge rst_n) begin
	if (!rst_n)
		frce_proc1 <= 1'b1;
	else if (wen && is_frce)
		frce_proc1 <= aliased({7'h0, frce_proc1, 24'h0}, hwdata, alias) >> 24;
end
assign proc1_off = frce_proc1;

always @ (*) begin
	hrdata = 32'h0;
	if (dp_valid && !dp_write) begin
		if (is_sysinfo)
			hrdata = CHIP_ID;
		else if (is_reset)
			hrdata = reset;
		else if (is_done)
			hrdata = ~reset & RESET_ALL;
		else if (is_pads)
			hrdata = pads[reg_off[6:2]];
		else if (is_ref_sel)
			hrdata = 32'h1 << clk_ref_ctrl[1:0];
		else if (is_sys_sel)
			hrdata = 32'h1 << clk_sys_ctrl[0];
		else if (is_clocks)
			hrdata = clocks[reg_off[6:2]];
		else if (is_xstatus)
			hrdata = {xosc_on, 18'h0, xosc_on, 10'h0, xosc[0][1:0]};
		else if (is_xosc)
			hrdata = xosc[reg_off[3:2]];
		else if (is_frce)
			hrdata = {7'h0, frce_proc1, 24'h0};
		else if (is_pll)
			hrdata = reg_off[3:2] == 2'd0 ? pll[0] | 32'h80000000 : pll[reg_off[3:2]];
	end
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
