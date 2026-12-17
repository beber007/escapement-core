// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The ROM both cores start in (rom.S): 128 words at 0x00000000, on each core's
// instruction port. rom.vh holds them, made by make -C fpga rom. Two AHB-Lite slaves,
// read only, zero wait states: the word is read at the address phase, as the SRAM's.

`default_nettype none

module soc_rom (
	input  wire        clk,
	input  wire [31:0] haddr0,
	input  wire        hready0,
	output reg  [31:0] hrdata0,
	input  wire [31:0] haddr1,
	input  wire        hready1,
	output reg  [31:0] hrdata1
);

function [31:0] word;
	input [6:0] n;
	reg [31:0] data;
begin
	case (n)
`include "rom.vh"
		default: data = 32'h0;
	endcase
	word = data;
end
endfunction

always @ (posedge clk) begin
	if (hready0)
		hrdata0 <= word(haddr0[8:2]);
	if (hready1)
		hrdata1 <= word(haddr1[8:2]);
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
