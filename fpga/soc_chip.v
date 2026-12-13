// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The registers of the RP2350 that Escapement Forth's examples/i2c.fs reaches besides the
// I2C controllers, at their addresses, so that it runs on the SoC unchanged:
//
//   0x40000000 SYSINFO CHIP_ID: an RP2350's part number, which i2c.fs tells the chip by
//   0x40020000 RESETS: RESET at 0x0, RESET_DONE at 0x8; bits 4 and 5 hold the I2C
//              controllers in reset (i2c_held), as on the RP2350, the other bits nothing
//   0x40028000 IO_BANK0 and 0x40038000 PADS_BANK0: written and read back, a word each;
//              the SoC's pins are fixed, so they do nothing
//
// Each block takes the RP2350's atomic aliases: its address plus 0x1000 XORs the value
// written into the register, plus 0x2000 sets its bits, plus 0x3000 clears them. Any
// other address of the range reads 0 and drops what is written.
//
// AHB-Lite slave, zero wait states; hsel covers 0x40000000 to 0x4003ffff.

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

	output wire [1:0]  i2c_held
);

assign hready_resp = 1'b1;
assign hresp = 1'b0;

localparam CHIP_ID   = 32'h00004927;   // part 0x0004, manufacturer 0x493 (Raspberry Pi)
localparam RESET_ALL = 32'h1fffffff;

reg        dp_valid;
reg        dp_write;
reg [17:0] dp_addr;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		dp_valid <= 1'b0;
		dp_write <= 1'b0;
		dp_addr <= 18'h0;
	end else if (hready) begin
		dp_valid <= hsel && htrans[1];
		dp_write <= hwrite;
		dp_addr <= haddr[17:0];
	end
end

wire [3:0]  block = dp_addr[17:14];     // 0x4000_0000 + block * 0x4000
wire [1:0]  alias = dp_addr[13:12];
wire [11:0] reg_off = dp_addr[11:0];

wire is_sysinfo = block == 4'h0 && dp_addr[13:0] == 14'h0;
wire is_reset   = block == 4'h8 && reg_off == 12'h000;
wire is_done    = block == 4'h8 && reg_off == 12'h008;
wire is_io      = block == 4'ha && reg_off[11:8] == 4'h0;
wire is_pads    = block == 4'he && reg_off[11:7] == 5'h0;

wire wen = dp_valid && dp_write;

function [31:0] aliased(input [31:0] old, input [31:0] value, input [1:0] how);
	case (how)
		2'd1:    aliased = old ^ value;
		2'd2:    aliased = old | value;
		2'd3:    aliased = old & ~value;
		default: aliased = value;
	endcase
endfunction

reg [31:0] reset;
reg [31:0] io [0:63];
reg [31:0] pads [0:31];

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n)
		reset <= RESET_ALL;
	else if (wen && is_reset)
		reset <= aliased(reset, hwdata, alias) & RESET_ALL;
end

always @ (posedge clk) begin
	if (wen && is_io)
		io[reg_off[7:2]] <= aliased(io[reg_off[7:2]], hwdata, alias);
	if (wen && is_pads)
		pads[reg_off[6:2]] <= aliased(pads[reg_off[6:2]], hwdata, alias);
end

assign i2c_held = reset[5:4];

always @ (*) begin
	hrdata = 32'h0;
	if (dp_valid && !dp_write) begin
		if (is_sysinfo)
			hrdata = CHIP_ID;
		else if (is_reset)
			hrdata = reset;
		else if (is_done)
			hrdata = ~reset & RESET_ALL;
		else if (is_io)
			hrdata = io[reg_off[7:2]];
		else if (is_pads)
			hrdata = pads[reg_off[6:2]];
	end
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
