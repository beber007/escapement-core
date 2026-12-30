// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// soc_ticks at several clocks: with cycles 12, the ticks of 1000 microseconds must take
// KHZ cycles exactly, each tick KHZ / 1000 cycles or one more; any other value of cycles
// must give ticks of that many cycles.
//
// Prints "ok" or the first differences, and exits 1 on one.

`timescale 1ns/1ps
`default_nettype none

module tb_ticks;

reg clk = 0, rst_n = 0;
always #5 clk = !clk;
reg [8:0] cycles = 9'd12;

integer errors = 0;

`define TICKS(n, khz) \
	wire [8:0] count_``n; wire wrap_``n; \
	soc_ticks #(.KHZ(khz)) t_``n (.clk(clk), .rst_n(rst_n), .en(1'b1), .cycles(cycles), \
		.count(count_``n), .wrap(wrap_``n)); \
	integer last_``n = -1, first_``n = -1, ticks_``n = 0, now_``n = 0; \
	always @ (posedge clk) if (rst_n) begin \
		now_``n = now_``n + 1; \
		if (^{wrap_``n, count_``n} === 1'bx) begin \
			if (errors < 5) $display("%0d kHz: an unknown wrap or count", khz); \
			errors = errors + 1; \
		end \
		if (wrap_``n) begin \
			if (last_``n >= 0 && cycles == 12 && (now_``n - last_``n < khz / 1000 || \
			    now_``n - last_``n > khz / 1000 + 1)) begin \
				$display("%0d kHz: a tick of %0d cycles", khz, now_``n - last_``n); \
				errors = errors + 1; \
			end \
			if (last_``n >= 0 && cycles != 12 && now_``n - last_``n != cycles) begin \
				$display("%0d kHz: a tick of %0d cycles, want %0d", khz, \
				         now_``n - last_``n, cycles); \
				errors = errors + 1; \
			end \
			if (first_``n < 0) first_``n = now_``n; \
			else ticks_``n = ticks_``n + 1; \
			if (cycles == 12 && ticks_``n == 1000 && now_``n - first_``n != khz) begin \
				$display("%0d kHz: 1000 ticks in %0d cycles", khz, now_``n - first_``n); \
				errors = errors + 1; \
			end \
			last_``n = now_``n; \
		end \
	end

`TICKS(a, 12500)
`TICKS(b, 18750)
`TICKS(c, 15000)
`TICKS(d, 12001)
`TICKS(e, 25999)

initial begin
	#20 rst_n = 1;
	#(10 * 26000 + 100);
	// The tick under way ends as it was loaded; the next starts from 7.
	cycles = 9'd7;
	last_a = -1; last_b = -1; last_c = -1; last_d = -1; last_e = -1;
	#(10 * 7 * 20);
	if (ticks_a < 1000 || ticks_b < 1000 || ticks_c < 1000 || ticks_d < 1000 ||
	    ticks_e < 1000) begin
		$display("too few ticks: %0d %0d %0d %0d %0d", ticks_a, ticks_b, ticks_c, ticks_d,
		         ticks_e);
		errors = errors + 1;
	end
	if (errors == 0)
		$display("ok");
	else begin
		$display("FAIL: %0d errors", errors);
		$finish(1);
	end
	$finish(0);
end

endmodule
