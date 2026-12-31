// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// hazard3_edf under a script of Escapement's host model (test/host/xh3edf/*.txt there),
// turned into steps by tools/xh3edf_steps.py: the same CSR accesses, each read held to
// the value the model gives. A script that passes here and on the host ties the model
// to the unit. As the scripts' README.md asks, the unit is left SETTLE cycles after
// each write, each read and each tick, the time held meanwhile by its halted input; a
// tick is one cycle not halted, the scripts writing 0 to EDFCTRL[31:16]. A read of
// EDFNEXT claims, as the core's does.
//
//   iverilog -g2005 -I hazard3/hdl [-P tb_edf_script.EDF_DM=1] -o tb_edf_script sim/unit/tb_edf_script.v \
//       hazard3/hdl/hazard3_edf.v
//   vvp -n tb_edf_script +steps=STEPS.hex [+settle=600]
//
// tools/xh3edf_replay.sh runs every script. Prints each difference, with the script's
// line, then "ok" or the count of them.

`timescale 1ns/1ps
`default_nettype none

module tb_edf_script #(
	parameter EDF_DM = 0     // the unit's, given by xh3edf_replay.sh
);

reg clk = 0, rst_n = 0;
always #5 clk = !clk;

reg  [11:0] addr = 0;
reg         wen = 0, ren = 0, halted = 1;
reg  [31:0] wdata = 0;
wire [31:0] rdata;
wire [15:0] irq_req;
wire        irq_overrun;

hazard3_edf #(.EDF_DM (EDF_DM)) dut (
	.clk (clk), .rst_n (rst_n),
	.addr (addr), .wen_m_mode (wen), .ren_m_mode (ren), .wdata (wdata),
	.wdata_raw (wdata), .rdata (rdata),
	.irq_req (irq_req), .irq_overrun (irq_overrun), .utime (),
	.trap_push (1'b0), .trap_pop (1'b0), .halted (halted)
);

localparam MAX = 4 * 4096;
reg [31:0] step [0:MAX-1];
reg [1023:0] file;
integer settle, s, n, errors = 0, done = 0;
reg [31:0] got, want;

task wait_settled;
	repeat (settle) @(negedge clk);
endtask

initial begin
	if (!$value$plusargs("steps=%s", file)) begin
		$display("no +steps=FILE");
		$fatal;
	end
	if (!$value$plusargs("settle=%d", settle))
		settle = 600;
	for (s = 0; s < MAX; s = s + 1)
		step[s] = 0;
	$readmemh(file, step);
	#20 rst_n = 1;
	@(negedge clk);
	for (s = 0; step[s] != 0; s = s + 4) begin
		case (step[s])
		1: begin   // w: the write takes effect at the next edge
			addr = step[s + 1]; wdata = step[s + 2]; wen = 1;
			@(negedge clk); wen = 0; addr = 0;
			wait_settled;
		end
		2: begin   // r: the value of the state before the edge, which a claim moves
			addr = step[s + 1]; ren = 1;
			#1 got = rdata;
			if (got !== step[s + 2]) begin
				$display("line %0d: CSR 0x%03x is 0x%0x, not 0x%0x", step[s + 3],
				         step[s + 1][11:0], got, step[s + 2]);
				errors = errors + 1;
			end
			@(negedge clk); ren = 0; addr = 0;
			wait_settled;
		end
		3: for (n = 0; n < step[s + 2]; n = n + 1) begin   // t: one cycle a tick
			halted = 0;
			@(negedge clk); halted = 1;
			wait_settled;
		end
		4: begin   // i: the line raised, the depth, and the overrun
			want = step[s + 2] == 32'hffffffff ? 0 : 32'h1 << step[s + 2];
			if (irq_req !== want[15:0] || irq_overrun !== step[s + 1][0]) begin
				$display("line %0d: irq_req 0x%04x, irq_overrun %0d, not 0x%04x, %0d",
				         step[s + 3], irq_req, irq_overrun, want[15:0], step[s + 1][0]);
				errors = errors + 1;
			end
		end
		default: begin
			$display("step %0d: kind %0d unknown", s / 4, step[s]);
			$fatal;
		end
		endcase
		done = done + 1;
	end
	$display("%0d steps", done);
	if (errors == 0)
		$display("ok");
	else begin
		$display("FAIL: %0d steps differ", errors);
		$fatal;
	end
	$finish(0);
end

endmodule

`default_nettype wire
