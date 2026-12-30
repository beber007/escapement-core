// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// soc_monitor in front of soc_sram, as soc.v puts them: two cores increment three
// counters with lr.w and sc.w, as Hazard3 issues them, the sc.w retried until it holds,
// between plain reads and writes of other words, some in the counters' granules. Counter
// 0 and counter 1 share a granule; counter 2 has its own. For +cycles=N cycles (200000
// by default), then each counter must equal the sc.w that held on it, all cores
// together: one more means two increments read the same value, one fewer a write lost.
// Between the lr.w and its sc.w, 0 to 7 cycles, where the other core may write.
// The sc.w that failed are counted, and must occur. Core 1 reaches the counters through
// the SRAM's mirror at +64 KiB, core 0 at their own addresses, and the plain writes
// through either: a write must clear a reservation made through the other address.
//
//   iverilog -g2005 -o tb_monitor fpga/test/tb_monitor.v fpga/soc_monitor.v \
//       fpga/soc_sram.v && vvp tb_monitor
//
// Prints "ok" or the first differences, and exits 1 on one.

`timescale 1ns/1ps
`default_nettype none

module tb_monitor;

reg clk = 0, rst_n = 0;
always #5 clk = !clk;

reg  [31:0] haddr [0:1];
reg  [1:0]  htrans [0:1];
reg         hwrite [0:1], hexcl [0:1];
reg  [31:0] hwdata [0:1];
wire        pass0, pass1, hexokay0, hexokay1;
wire        hready0, hready1;
wire [31:0] hrdata0, hrdata1;

soc_monitor mon (
	.clk (clk), .rst_n0 (rst_n), .rst_n1 (rst_n),
	.sel0 (1'b1), .haddr0 (haddr[0]), .htrans0 (htrans[0]), .hwrite0 (hwrite[0]),
	.hexcl0 (hexcl[0]), .hready0 (hready0), .pass0 (pass0), .hexokay0 (hexokay0),
	.sel1 (1'b1), .haddr1 (haddr[1]), .htrans1 (htrans[1]), .hwrite1 (hwrite[1]),
	.hexcl1 (hexcl[1]), .hready1 (hready1), .pass1 (pass1), .hexokay1 (hexokay1)
);

soc_sram #(.W_WORDS (6)) sram (
	.clk (clk), .rst_n (rst_n), .live1 (1'b1),
	.i0_haddr (32'h0), .i0_htrans (2'b00), .i0_hready (1'b1), .i0_hrdata (),
	.i1_haddr (32'h0), .i1_htrans (2'b00), .i1_hready (1'b1), .i1_hrdata (),
	.d0_haddr (haddr[0]), .d0_hwrite (hwrite[0]), .d0_htrans (pass0 ? htrans[0] : 2'b00),
	.d0_hsize (3'd2), .d0_hready (hready0), .d0_hready_resp (hready0),
	.d0_hwdata (hwdata[0]), .d0_hrdata (hrdata0),
	.d1_haddr (haddr[1]), .d1_hwrite (hwrite[1]), .d1_htrans (pass1 ? htrans[1] : 2'b00),
	.d1_hsize (3'd2), .d1_hready (hready1), .d1_hready_resp (hready1),
	.d1_hwdata (hwdata[1]), .d1_hrdata (hrdata1)
);

// The counters at bytes 0, 4 (one granule) and 8; plain writes go to 12 (counter 2's
// granule) and 16 to 60.
localparam N_CTR = 3;
integer held [0:N_CTR-1];
integer failed, k, cycles, errors, c;
reg [31:0] seed, r;

function [31:0] rnd(input integer dummy);
begin
	// xorshift32: a linear congruence's low bits repeat too soon for the choices here.
	seed = seed ^ (seed << 13);
	seed = seed ^ (seed >> 17);
	seed = seed ^ (seed << 5);
	rnd = seed;
end
endfunction

// Each core's state: 0 idle, 1 an lr.w in its data phase, 2 an sc.w in its data phase,
// 3 a plain access in its data phase.
integer st [0:1];
reg issued [0:1];
integer gap [0:1];
integer ctr [0:1];
reg [31:0] val [0:1];
wire [31:0] rdata [0:1];
assign rdata[0] = hrdata0;
assign rdata[1] = hrdata1;
wire okay [0:1];
assign okay[0] = hexokay0;
assign okay[1] = hexokay1;
wire ready [0:1];
assign ready[0] = hready0;
assign ready[1] = hready1;

// The modules' lines: an if takes an unknown for false, whatever it tests.
always @ (negedge clk) if (rst_n && ^{hready0, hready1, hexokay0, hexokay1, pass0, pass1} ===
                                   1'bx) begin
	if (errors < 5)
		$display("FAIL: an unknown line, at %0t", $time);
	errors = errors + 1;
end

initial begin
	if (!$value$plusargs("cycles=%d", cycles)) cycles = 200000;
	seed = 32'h2468ace1;
	errors = 0; failed = 0;
	for (c = 0; c < N_CTR; c = c + 1) held[c] = 0;
	for (c = 0; c < 2; c = c + 1) begin
		haddr[c] = 0; htrans[c] = 0; hwrite[c] = 0; hexcl[c] = 0; hwdata[c] = 0;
		st[c] = 0; ctr[c] = 0; val[c] = 0;
	end
	repeat (2) @(posedge clk);
	rst_n = 1;
	// The counters cleared through core 0's port, one write each.
	for (c = 0; c < N_CTR; c = c + 1) begin
		@(negedge clk);
		htrans[0] = 2'b10; hwrite[0] = 1; haddr[0] = 4 * c;
		@(posedge clk);
		#1;
		htrans[0] = 2'b00; hwrite[0] = 0; hwdata[0] = 0;
	end
	@(posedge clk);
	for (k = 0; k < cycles; k = k + 1) begin
		@(negedge clk);
		for (c = 0; c < 2; c = c + 1) begin
			if (ready[c]) begin
				// The data phase that ends at the next edge, its hwdata held until then.
				htrans[c] = 2'b00; hexcl[c] = 0; hwrite[c] = 0;
				case (st[c])
				1: begin
					// lr.w done: the sc.w of the value plus one follows.
					if (!okay[c]) begin
						$display("cycle %0d: core %0d: lr.w refused", k, c);
						errors = errors + 1;
					end
					val[c] = rdata[c] + 1;
					r = rnd(0);
					gap[c] = r[2:0];
					st[c] = 5;
				end
				2: begin
					if (okay[c] && val[c] !== held[ctr[c]] + 1 && errors < 5) begin
						$display("cycle %0d: core %0d: sc.w of %0d held on counter %0d, at %0d",
						         k, c, val[c], ctr[c], held[ctr[c]]);
						errors = errors + 1;
					end
					if (okay[c])
						held[ctr[c]] = held[ctr[c]] + 1;
					else
						failed = failed + 1;
					st[c] = okay[c] ? 0 : 4;
				end
				3: st[c] = 0;
				endcase
				// 0 to 7 cycles between the lr.w and the sc.w, as code between them.
				if (st[c] == 5) begin
					if (gap[c] == 0) begin
						htrans[c] = 2'b10; hexcl[c] = 1; hwrite[c] = 1;
						haddr[c] = 4 * ctr[c] | c << 16;
						st[c] = 2;
					end else
						gap[c] = gap[c] - 1;
				end
				if (st[c] == 0 || st[c] == 4) begin
					r = rnd(0);
					if (st[c] == 4 || r[1:0] != 0) begin
						// An increment, or its retry: lr.w.
						if (st[c] != 4)
							ctr[c] = r[3:2] % N_CTR;
						htrans[c] = 2'b10; hexcl[c] = 1; hwrite[c] = 0;
						haddr[c] = 4 * ctr[c] | c << 16;
						st[c] = 1;
					end else if (r[4]) begin
						// A plain access: a read anywhere, a write off the counters.
						htrans[c] = 2'b10; hwrite[c] = r[5];
						haddr[c] = (r[5] ? (r[8:6] == 0 ? 12 : 16 + 4 * r[11:9]) :
						            4 * r[11:8]) | r[12] << 16;
						st[c] = 3;
					end
				end
			end
		end
		for (c = 0; c < 2; c = c + 1)
			issued[c] = ready[c] && htrans[c][1];
		@(posedge clk);
		#1;
		// The write data of the data phases that start at this edge.
		for (c = 0; c < 2; c = c + 1)
			if (issued[c])
				hwdata[c] = st[c] == 2 ? val[c] : rnd(0);
	end
	// The last transfers finish; then core 0 reads the counters back.
	@(negedge clk);
	for (c = 0; c < 2; c = c + 1) begin
		htrans[c] = 2'b00; hexcl[c] = 0; hwrite[c] = 0;
	end
	// An sc.w in its data phase still ends, and counts if it held.
	for (k = 0; k < 2; k = k + 1) begin
		for (c = 0; c < 2; c = c + 1)
			if (ready[c] && st[c] == 2) begin
				if (okay[c])
					held[ctr[c]] = held[ctr[c]] + 1;
				st[c] = 0;
			end
		@(negedge clk);
	end
	repeat (4) @(posedge clk);
	for (c = 0; c < N_CTR; c = c + 1) begin
		@(negedge clk);
		htrans[0] = 2'b10; haddr[0] = 4 * c;
		@(negedge clk);
		htrans[0] = 2'b00;
		r = hrdata0;
		$display("counter %0d: %0d, %0d sc.w held", c, r, held[c]);
		if (r !== held[c]) errors = errors + 1;
	end
	$display("%0d sc.w failed", failed);
	if (errors == 0 && failed > 0)
		$display("ok");
	else begin
		$display("FAIL: %0d errors", errors);
		$finish(1);
	end
	$finish(0);
end

endmodule

`default_nettype wire
