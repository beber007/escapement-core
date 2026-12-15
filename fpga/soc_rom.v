// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// Core 1's ROM, where it starts (core1_rom.S): 64 words at 0x00000000, on its
// instruction port. core1_rom.vh holds them, made by make -C fpga rom. AHB-Lite slave,
// read only, zero wait states: the word is read at the address phase, as the SRAM's.

`default_nettype none

module soc_rom (
	input  wire        clk,
	input  wire [31:0] haddr,
	input  wire        hready,
	output reg  [31:0] hrdata
);

reg [31:0] data;
always @ (*) begin
	data = 32'h0;
	case (haddr[7:2])
`include "core1_rom.vh"
		default: data = 32'h0;
	endcase
end

always @ (posedge clk)
	if (hready)
		hrdata <= data;

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
