// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The SRAM of the SoC: zero wait states on both of the core's ports, which never wait
// for each other, as sim/rp2350's tb with --no-contention. The memory is held twice,
// each copy a block RAM of one write port and one read port: every write goes to both,
// the instruction port reads one copy and the data port the other. A read in the cycle
// of a write to the same word gets the bytes written (the bypass below), as a single
// memory would give them.
//
// AHB-Lite, both ports: a transfer's address is taken at the rising edge of its address
// phase, the memory read then, and HRDATA comes in the data phase, from the memory's
// registered output. A write's data comes in its data phase, and is written at the end
// of it, to the word its address phase gave.

`default_nettype none

module soc_sram #(
	parameter W_WORDS = 14            // 2^14 words, 64 KiB
) (
	input  wire        clk,
	input  wire        rst_n,

	input  wire [31:0] i_haddr,
	input  wire [1:0]  i_htrans,
	output wire        i_hready,
	output wire        i_hresp,
	output wire [31:0] i_hrdata,

	input  wire [31:0] d_haddr,
	input  wire        d_hwrite,
	input  wire [1:0]  d_htrans,
	input  wire [2:0]  d_hsize,
	output wire        d_hready,
	output wire        d_hresp,
	input  wire [31:0] d_hwdata,
	output wire [31:0] d_hrdata
);

assign i_hready = 1'b1;
assign i_hresp = 1'b0;
assign d_hready = 1'b1;
assign d_hresp = 1'b0;

// The data phase of the data port's write: its word and its bytes.
reg              dph_write;
reg [W_WORDS-1:0] dph_word;
reg [3:0]        dph_bytes;

wire [3:0] bytes_of_size =
	d_hsize == 3'd0 ? 4'b0001 << d_haddr[1:0] :
	d_hsize == 3'd1 ? 4'b0011 << {d_haddr[1], 1'b0} : 4'b1111;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		dph_write <= 1'b0;
		dph_word <= {W_WORDS{1'b0}};
		dph_bytes <= 4'h0;
	end else begin
		dph_write <= d_htrans[1] && d_hwrite;
		dph_word <= d_haddr[W_WORDS+1:2];
		dph_bytes <= bytes_of_size;
	end
end

wire              we = dph_write;
wire [W_WORDS-1:0] i_word = i_haddr[W_WORDS+1:2];
wire [W_WORDS-1:0] d_word = d_haddr[W_WORDS+1:2];

// The bypass: the word each port reads, if a write to it ends in this cycle.
reg        i_hit, d_hit;
reg [3:0]  hit_bytes;
reg [31:0] hit_data;
always @ (posedge clk) begin
	i_hit <= we && i_word == dph_word;
	d_hit <= we && d_word == dph_word;
	hit_bytes <= dph_bytes;
	hit_data <= d_hwdata;
end

wire [31:0] i_raw, d_raw;
soc_sram_copy #(.W_WORDS(W_WORDS)) copy_i (
	.clk   (clk),
	.we    (we),
	.wbyte (dph_bytes),
	.waddr (dph_word),
	.wdata (d_hwdata),
	.raddr (i_word),
	.rdata (i_raw)
);
soc_sram_copy #(.W_WORDS(W_WORDS)) copy_d (
	.clk   (clk),
	.we    (we),
	.wbyte (dph_bytes),
	.waddr (dph_word),
	.wdata (d_hwdata),
	.raddr (d_word),
	.rdata (d_raw)
);

function [31:0] merge;
	input [31:0] raw;
	input        hit;
	input [3:0]  bytes;
	input [31:0] data;
	integer b;
begin
	for (b = 0; b < 4; b = b + 1)
		merge[8 * b +: 8] = hit && bytes[b] ? data[8 * b +: 8] : raw[8 * b +: 8];
end
endfunction

assign i_hrdata = merge(i_raw, i_hit, hit_bytes, hit_data);
assign d_hrdata = merge(d_raw, d_hit, hit_bytes, hit_data);

endmodule

// One copy: a write port with byte enables and a registered read port, four memories
// of a byte, so that yosys maps each to block RAMs of one write and one read port.
module soc_sram_copy #(
	parameter W_WORDS = 14
) (
	input  wire               clk,
	input  wire               we,
	input  wire [3:0]         wbyte,
	input  wire [W_WORDS-1:0] waddr,
	input  wire [31:0]        wdata,
	input  wire [W_WORDS-1:0] raddr,
	output wire [31:0]        rdata
);

genvar b;
generate
for (b = 0; b < 4; b = b + 1) begin: lane
	reg [7:0] mem [0:(1 << W_WORDS) - 1];
	reg [7:0] q;
	always @ (posedge clk) begin
		if (we && wbyte[b])
			mem[waddr] <= wdata[8 * b +: 8];
		q <= mem[raddr];
	end
	assign rdata[8 * b +: 8] = q;
end
endgenerate

endmodule
