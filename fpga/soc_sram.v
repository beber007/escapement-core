// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The SRAM of the SoC, for two cores: four ports, the instruction and the data port of
// each core, with zero wait states but when both cores write one stripe at once.
//
// The words are striped on address bits 3:2, four stripes of 16 KiB. Each stripe has one
// write port, which either core's data port writes, and four copies, one read by each
// of the four ports: every write goes to the four copies of its stripe. Two writes to
// one stripe in one cycle: one lands, the other a cycle later, its core's HREADY low
// for that cycle, as on the RP2350, whose SRAM banks also take one access a cycle. The
// winner alternates, so that the core that waited wins the next conflict.
//
// A read in the cycle a write to its word lands gets the bytes written, whichever
// core's write it is (the bypass below), as a single memory would give them. Without it
// a core could read a word the other core's write had already reached, and the litmus
// test SB end in its weak outcome.
//
// AHB-Lite, all ports: a transfer's address is taken at the rising edge of its address
// phase, if HREADY says the core takes it, and the memory read then; HRDATA comes in
// the data phase, from the memory's registered output. A write's data comes in its data
// phase, and lands at the end of it, or of the cycle after when it lost to the other
// core. HREADY low during a data phase holds the next address phase, which this memory
// takes only once HREADY is high: its data phase registers move with HREADY. A write
// lands once: a data phase held by another slave's wait would not write it again.

`default_nettype none

module soc_sram #(
	parameter W_WORDS = 14            // 2^14 words, 64 KiB
) (
	input  wire        clk,
	input  wire        rst_n,
	input  wire        live1,          // core 1 out of reset

	// The instruction ports: never wait, never write.
	input  wire [31:0] i0_haddr,
	input  wire [1:0]  i0_htrans,
	input  wire        i0_hready,
	output wire [31:0] i0_hrdata,
	input  wire [31:0] i1_haddr,
	input  wire [1:0]  i1_htrans,
	input  wire        i1_hready,
	output wire [31:0] i1_hrdata,

	// The data ports. hready is the core's, the AND of every slave's; hready_resp is
	// this memory's own. htrans is the core's gated by this memory's select.
	input  wire [31:0] d0_haddr,
	input  wire        d0_hwrite,
	input  wire [1:0]  d0_htrans,
	input  wire [2:0]  d0_hsize,
	input  wire        d0_hready,
	output wire        d0_hready_resp,
	input  wire [31:0] d0_hwdata,
	output wire [31:0] d0_hrdata,
	input  wire [31:0] d1_haddr,
	input  wire        d1_hwrite,
	input  wire [1:0]  d1_htrans,
	input  wire [2:0]  d1_hsize,
	input  wire        d1_hready,
	output wire        d1_hready_resp,
	input  wire [31:0] d1_hwdata,
	output wire [31:0] d1_hrdata
);

localparam W_ROW = W_WORDS - 2;   // the word within its stripe

function [3:0] bytes_of;
	input [2:0] size;
	input [1:0] a;
begin
	bytes_of = size == 3'd0 ? 4'b0001 << a :
	           size == 3'd1 ? 4'b0011 << {a[1], 1'b0} : 4'b1111;
end
endfunction

// Each data port's pending write: taken with its address phase, cleared when it lands.
// Core 1's is dropped if core 1 is reset first: its data would be the reset's zero.
reg               pend0, pend1;
reg [W_WORDS-1:0] word0, word1;
reg [3:0]         bytes0, bytes1;
reg               prio1;          // the core that wins the next conflict: 1 if core 1

wire [1:0] stripe0 = word0[1:0];
wire [1:0] stripe1 = word1[1:0];
wire       clash = pend0 && pend1 && stripe0 == stripe1;
wire       land0 = pend0 && !(clash && prio1);
wire       land1 = pend1 && live1 && !(clash && !prio1);

wire take0 = d0_hready && d0_htrans[1];
wire take1 = d1_hready && d1_htrans[1];

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		pend0 <= 1'b0;
		pend1 <= 1'b0;
		word0 <= {W_WORDS{1'b0}};
		word1 <= {W_WORDS{1'b0}};
		bytes0 <= 4'h0;
		bytes1 <= 4'h0;
		prio1 <= 1'b0;
	end else begin
		if (clash)
			prio1 <= !prio1;
		// A core whose write waits has HREADY low: it presents no new address phase.
		if (take0) begin
			pend0 <= d0_hwrite;
			word0 <= d0_haddr[W_WORDS+1:2];
			bytes0 <= bytes_of(d0_hsize, d0_haddr[1:0]);
		end else if (land0) begin
			pend0 <= 1'b0;
		end
		if (take1) begin
			pend1 <= d1_hwrite;
			word1 <= d1_haddr[W_WORDS+1:2];
			bytes1 <= bytes_of(d1_hsize, d1_haddr[1:0]);
		end else if (land1 || !live1) begin
			pend1 <= 1'b0;
		end
	end
end

// The loser of a clash waits a cycle: known from registers at the start of the cycle.
assign d0_hready_resp = !(pend0 && !land0);
assign d1_hready_resp = !(pend1 && !land1);

// What lands on each stripe in this cycle: core 0's write or core 1's, never both.
wire [3:0] we0 = land0 ? 4'b0001 << stripe0 : 4'b0000;
wire [3:0] we1 = land1 ? 4'b0001 << stripe1 : 4'b0000;
wire [3:0] we  = we0 | we1;

// The four read ports, in the order I0, D0, I1, D1, packed. A data port whose core
// waits presents its next address phase again; it is read again then.
wire [4*W_WORDS-1:0] rword = {d1_haddr[W_WORDS+1:2], i1_haddr[W_WORDS+1:2],
                              d0_haddr[W_WORDS+1:2], i0_haddr[W_WORDS+1:2]};

wire [16*32-1:0] raw;             // port p, stripe t at 32 * (4 * p + t)

genvar p, t;
generate
for (t = 0; t < 4; t = t + 1) begin: stripe
	// Core 1's write where it lands here, else core 0's.
	wire [W_ROW-1:0] wrow   = we1[t] ? word1[W_WORDS-1:2] : word0[W_WORDS-1:2];
	wire [3:0]       wbytes = we1[t] ? bytes1 : bytes0;
	wire [31:0]      wdata  = we1[t] ? d1_hwdata : d0_hwdata;
	for (p = 0; p < 4; p = p + 1) begin: copy
		soc_sram_copy #(.W_WORDS(W_ROW)) mem (
			.clk   (clk),
			.we    (we[t]),
			.wbyte (wbytes),
			.waddr (wrow),
			.wdata (wdata),
			.raddr (rword[W_WORDS * p + 2 +: W_ROW]),
			.rdata (raw[32 * (4 * p + t) +: 32])
		);
	end
end
endgenerate

function [31:0] merge;
	input [31:0] r;
	input        h;
	input [3:0]  bytes;
	input [31:0] data;
	integer b;
begin
	for (b = 0; b < 4; b = b + 1)
		merge[8 * b +: 8] = h && bytes[b] ? data[8 * b +: 8] : r[8 * b +: 8];
end
endfunction


// For each read port: the stripe it read, and the bypass, the bytes a write to its word
// landed in the cycle of its read.
wire [4*32-1:0] rdata;
genvar q;
generate
for (q = 0; q < 4; q = q + 1) begin: rd
	wire [W_WORDS-1:0]   word = rword[W_WORDS * q +: W_WORDS];
	// The write landing on its stripe in this cycle: core 0's or core 1's, never both.
	wire        by0 = we0[word[1:0]] && word0 == word;
	wire        by1 = we1[word[1:0]] && word1 == word;
	reg  [1:0]  rstripe;
	reg         hit;
	reg  [3:0]  hbytes;
	reg  [31:0] hdata;
	always @ (posedge clk) begin
		rstripe <= word[1:0];
		hit <= by0 || by1;
		hbytes <= by1 ? bytes1 : bytes0;
		hdata <= by1 ? d1_hwdata : d0_hwdata;
	end
	assign rdata[32 * q +: 32] = merge(raw[32 * (4 * q + rstripe) +: 32], hit, hbytes,
	                                  hdata);
end
endgenerate


assign i0_hrdata = rdata[31:0];
assign d0_hrdata = rdata[63:32];
assign i1_hrdata = rdata[95:64];
assign d1_hrdata = rdata[127:96];

endmodule

// One copy: a write port with byte enables and a registered read port, four memories
// of a byte, so that yosys maps each to block RAMs of one write and one read port.
module soc_sram_copy #(
	parameter W_WORDS = 12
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

`ifndef YOSYS
`default_nettype wire
`endif
