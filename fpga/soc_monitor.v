// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The global exclusive monitor of the SRAM, for the two cores' lr.w, sc.w and AMOs, as
// the RP2350's bus fabric has one: Hazard3 keeps only a local monitor, and takes from
// HEXOKAY whether its exclusive access held (Hazard3's doc, "Instruction timings";
// test/sim/tb_cxxrtl/tb.cpp, whose monitor this one follows).
//
// An exclusive read reserves its 8-byte granule for its core. An exclusive write
// succeeds if its core's reservation still holds that granule; it clears the
// reservation, and when it fails it must not write: pass_c goes low in its address
// phase, and the SoC hides it from the SRAM. A write of the other core to the granule,
// exclusive or not, clears the reservation, as long as it writes; one still in its data
// phase keeps an exclusive read from reserving the granule. Software retries what
// fails, so a failure is always allowed, a success only when nothing else wrote.
//
// Two accesses in one cycle are ordered core 1's plain write first, then core 0's
// access, then core 1's exclusive one: core 0's exclusive write fails on core 1's plain
// one, core 1's on any write of core 0. Neither core's exclusive write fails the other's
// in turn, so two cores retrying in step cannot both fail for ever.
//
// HEXOKAY is registered for the data phase: 1 for an exclusive read of the SRAM, an
// exclusive write's success, and anything else, which Hazard3 ignores; 0 for an
// exclusive access outside the SRAM, which has no monitor. That faults an AMO there,
// not an lr.w, whose sc.w would then fail for ever: soc.v gives such an access AHB's
// ERROR instead, and sends it nowhere.

`default_nettype none

module soc_monitor #(
	parameter W_SRAM = 16      // the SRAM's bytes, 2^W_SRAM, mirrored over its range
) (
	input  wire        clk,
	input  wire        rst_n0,     // core 0's reset
	input  wire        rst_n1,     // core 1's

	input  wire        sel0,       // the address phase is the SRAM's
	input  wire [31:0] haddr0,
	input  wire [1:0]  htrans0,
	input  wire        hwrite0,
	input  wire        hexcl0,
	input  wire        hready0,
	output wire        pass0,      // low: an exclusive write that fails, not to be done
	output reg         hexokay0,

	input  wire        sel1,
	input  wire [31:0] haddr1,
	input  wire [1:0]  htrans1,
	input  wire        hwrite1,
	input  wire        hexcl1,
	input  wire        hready1,
	output wire        pass1,
	output reg         hexokay1
);

wire take0 = hready0 && htrans0[1];
wire take1 = hready1 && htrans1[1];
// A granule by its place in the SRAM alone: a write through a mirror of an address
// clears the reservation of the address.
localparam W_G = W_SRAM - 3;
wire [W_G-1:0] g0 = haddr0[W_SRAM-1:3];
wire [W_G-1:0] g1 = haddr1[W_SRAM-1:3];
wire same = g0 == g1;

reg        res_v0, res_v1;
reg [W_G-1:0] res_a0, res_a1;

wire xw0 = take0 && sel0 && hwrite0 && hexcl0;
wire xw1 = take1 && sel1 && hwrite1 && hexcl1;
wire xr0 = take0 && sel0 && !hwrite0 && hexcl0;
wire xr1 = take1 && sel1 && !hwrite1 && hexcl1;

// Whether each exclusive write holds, with the order above.
wire plain_w1 = take1 && sel1 && hwrite1 && !hexcl1;
wire ok0 = res_v0 && res_a0 == g0 && !(plain_w1 && same);
assign pass0 = !(xw0 && !ok0);
wire w0 = take0 && sel0 && hwrite0 && pass0;          // core 0 writes the SRAM
wire ok1 = res_v1 && res_a1 == g1 && !(w0 && same);
assign pass1 = !(xw1 && !ok1);
wire w1 = take1 && sel1 && hwrite1 && pass1;

// The write of each core in its data phase, and its granule: it lands at the end of
// that phase, which the SRAM may stretch by a cycle when both cores write one stripe.
// A read taken before then does not see it.
reg        pend0, pend1;
reg [W_G-1:0] pend_g0, pend_g1;

always @ (posedge clk or negedge rst_n0) begin
	if (!rst_n0) begin
		pend0 <= 1'b0;
		pend_g0 <= {W_G{1'b0}};
	end else if (hready0) begin
		pend0 <= w0;
		pend_g0 <= g0;
	end
end

always @ (posedge clk or negedge rst_n1) begin
	if (!rst_n1) begin
		pend1 <= 1'b0;
		pend_g1 <= {W_G{1'b0}};
	end else if (hready1) begin
		pend1 <= w1;
		pend_g1 <= g1;
	end
end

always @ (posedge clk or negedge rst_n0) begin
	if (!rst_n0) begin
		res_v0 <= 1'b0;
		res_a0 <= {W_G{1'b0}};
		hexokay0 <= 1'b1;
	end else begin
		if (xr0) begin
			res_a0 <= g0;
			// A write of the other core taken in this cycle, or still in its data phase,
			// may land after the read: the read does not see it, so it ends the
			// reservation at once.
			res_v0 <= !(w1 && same) && !(pend1 && pend_g1 == g0);
		end else if (xw0 || w1 && g1 == res_a0) begin
			res_v0 <= 1'b0;
		end
		if (hready0)
			hexokay0 <= !(htrans0[1] && hexcl0) || sel0 && (hwrite0 ? ok0 : 1'b1);
	end
end

always @ (posedge clk or negedge rst_n1) begin
	if (!rst_n1) begin
		res_v1 <= 1'b0;
		res_a1 <= {W_G{1'b0}};
		hexokay1 <= 1'b1;
	end else begin
		if (xr1) begin
			res_a1 <= g1;
			// The same.
			res_v1 <= !(w0 && same) && !(pend0 && pend_g0 == g1);
		end else if (xw1 || w0 && g0 == res_a1) begin
			res_v1 <= 1'b0;
		end
		if (hready1)
			hexokay1 <= !(htrans1[1] && hexcl1) || sel1 && (hwrite1 ? ok1 : 1'b1);
	end
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
