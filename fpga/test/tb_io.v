// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// soc_io: the pins' functions and their atomic aliases; each of a pin's four events,
// enabled and not, on IO_IRQ_BANK0; an edge that comes in the cycle its bit is cleared;
// INTF; STATUS; a pin high at reset, which is no edge; the registers left out. A second
// one has GPIO 2 alone.

`timescale 1ns/1ps
`default_nettype none

module tb_io;

reg clk = 1'b0;
always #5 clk = !clk;
reg rst_n = 1'b0;

reg         hsel = 1'b0, hsel2 = 1'b0, hwrite = 1'b0;
reg  [31:0] haddr = 32'h0, hwdata = 32'h0;
reg  [1:0]  htrans = 2'b00;
wire [31:0] hrdata, hrdata1, hrdata2, pwm_sel;
wire        hready_resp, hresp, irq, irq2;
reg  [31:0] pins = 32'h00000400;   // GPIO 10 high from the start, a button held
reg  [31:0] pad_out = 32'h0;

soc_io dut (
	.clk(clk), .rst_n(rst_n),
	.hsel(hsel), .haddr(haddr), .hwrite(hwrite), .htrans(htrans), .hready(1'b1),
	.hwdata(hwdata), .hready_resp(hready_resp), .hresp(hresp), .hrdata(hrdata1),
	.pins_in(pins), .pad_out(pad_out), .pwm_sel(pwm_sel), .irq(irq)
);

soc_io #(.PINS(32'h00000004)) one (
	.clk(clk), .rst_n(rst_n),
	.hsel(hsel2), .haddr(haddr), .hwrite(hwrite), .htrans(htrans), .hready(1'b1),
	.hwdata(hwdata), .hready_resp(), .hresp(), .hrdata(hrdata2),
	.pins_in(pins), .pad_out(pad_out), .pwm_sel(), .irq(irq2)
);
assign hrdata = hrdata1 | hrdata2;

integer errors = 0;

// The module's lines: an if takes an unknown for false, whatever it tests.
always @ (negedge clk) if (rst_n && ^{pwm_sel, irq} === 1'bx) begin
	if (errors < 5)
		$display("FAIL: an unknown line, at %0t", $time);
	errors = errors + 1;
end

// The bus: no wait and no error, whatever is asked.
always @ (negedge clk) if (rst_n && {hready_resp, hresp} !== 2'b10) begin
	if (errors < 5)
		$display("FAIL: hready_resp %b, hresp %b, at %0t", hready_resp, hresp, $time);
	errors = errors + 1;
end

// A wait that never ends is a failure, not a bench that hangs.
initial begin
	#1_000_000;
	$display("FAIL: timeout");
	$fatal;
end

task check(input ok, input [8*56-1:0] what);
	if (ok !== 1'b1) begin   // an unknown too
		errors = errors + 1;
		$display("FAIL: %0s", what);
	end
endtask

reg second = 1'b0;   // the bus goes to the one with GPIO 2 alone

task wr(input [15:0] a, input [31:0] d);
	begin
		@(negedge clk);
		hsel = !second; hsel2 = second;
		haddr = 32'h40028000 | a; hwrite = 1'b1; htrans = 2'b10;
		@(negedge clk);
		hsel = 1'b0; hsel2 = 1'b0; htrans = 2'b00; hwdata = d;
		@(negedge clk);
	end
endtask

reg [31:0] rd_v;
task rd(input [15:0] a);
	begin
		@(negedge clk);
		hsel = !second; hsel2 = second;
		haddr = 32'h40028000 | a; hwrite = 1'b0; htrans = 2'b10;
		@(negedge clk);
		hsel = 1'b0; hsel2 = 1'b0; htrans = 2'b00;
		rd_v = hrdata;
		@(negedge clk);
	end
endtask

localparam XOR = 16'h1000, SET = 16'h2000, CLR = 16'h3000;
localparam INTR0 = 16'h230, INTR1 = 16'h234, INTR3 = 16'h23c;
localparam INTE0 = 16'h248, INTE1 = 16'h24c, INTE3 = 16'h254;
localparam INTF0 = 16'h260, INTF2 = 16'h268;
localparam INTS0 = 16'h278, INTS1 = 16'h27c, INTS2 = 16'h280, INTS3 = 16'h284;

integer i;

initial begin
	repeat (3) @(negedge clk);
	rst_n = 1'b1;
	repeat (6) @(negedge clk);

	// GPIO 10, high since before the reset: its level, and no edge.
	rd(INTR1); check(rd_v == 32'h11111211, "INTR1: GPIO 10 high at reset is no edge");
	rd(INTR0); check(rd_v == 32'h11111111, "INTR0: every pin low");
	check(!irq, "no interrupt at reset");

	// The functions.
	rd(16'h004); check(rd_v == 32'h1f, "GPIO0_CTRL at reset");
	rd(16'h0fc); check(rd_v == 32'h1f, "GPIO31_CTRL at reset");
	check(pwm_sel == 32'h0, "no pin given to PWM at reset");
	wr(16'h004 + 8 * 25, 32'hffffffe4);
	rd(16'h004 + 8 * 25); check(rd_v == 32'h4, "GPIO25_CTRL: FUNCSEL alone kept");
	check(pwm_sel == 32'h02000000, "GPIO 25 given to PWM");
	wr(16'h004 + 8 * 25 + XOR, 32'h1);
	rd(16'h004 + 8 * 25); check(rd_v == 32'h5, "GPIO25_CTRL through the XOR alias");
	check(pwm_sel == 32'h0, "GPIO 25 back to SIO");
	wr(16'h004 + 8 * 2 + CLR, 32'h1b);
	rd(16'h004 + 8 * 2); check(rd_v == 32'h4, "GPIO2_CTRL through the CLR alias");
	wr(16'h004 + 8 * 2 + SET, 32'h1);
	rd(16'h004 + 8 * 2); check(rd_v == 32'h5, "GPIO2_CTRL through the SET alias");
	rd(16'h004 + 8 * 3); check(rd_v == 32'h1f, "GPIO3_CTRL untouched");

	// GPIO 3 rises: the edge kept, no interrupt until enabled.
	@(negedge clk); pins[3] = 1'b1;
	repeat (2) @(negedge clk);
	rd(INTR0); check(rd_v == 32'h1111a111, "INTR0: GPIO 3 high, its rising edge kept");
	check(!irq, "no interrupt with INTE clear");
	wr(INTE0 + SET, 32'h00008000);
	check(irq, "the interrupt once EDGE_HIGH is enabled");
	rd(INTS0); check(rd_v == 32'h00008000, "INTS0");
	rd(INTE0); check(rd_v == 32'h00008000, "INTE0 read back");
	rd(16'h000 + 8 * 3); check(rd_v == 32'h04020000, "GPIO3_STATUS: IRQTOPROC, INFROMPAD");
	wr(INTR0, 32'h00008000);
	check(!irq, "cleared by a 1 written to INTR");
	rd(INTR0); check(rd_v == 32'h11112111, "INTR0: the level stays");

	// It falls: EDGE_LOW, which is not enabled; then LEVEL_LOW, which follows the pin.
	@(negedge clk); pins[3] = 1'b0;
	repeat (2) @(negedge clk);
	rd(INTR0); check(rd_v == 32'h11115111, "INTR0: the falling edge kept");
	check(!irq, "EDGE_LOW not enabled");
	wr(INTE0, 32'h00001000);
	check(irq, "LEVEL_LOW enabled, the pin low");
	wr(INTR0, 32'h0000f000);
	rd(INTR0); check(rd_v == 32'h11111111, "a level is not cleared by a write");
	check(irq, "nor its interrupt");
	@(negedge clk); pins[3] = 1'b1;
	@(negedge clk); check(!irq, "LEVEL_LOW gone with the pin high");
	@(negedge clk); pins[3] = 1'b0;
	wr(INTE0 + CLR, 32'h00001000);
	wr(INTR0, 32'hffffffff);
	rd(INTR0); check(rd_v == 32'h11111111, "INTR0 cleared");

	// An edge in the very cycle its bit is cleared stays: GPIO 5 rises, falls, and
	// rises again as the write that clears its EDGE_HIGH ends.
	@(negedge clk); pins[5] = 1'b1;
	@(negedge clk); pins[5] = 1'b0;
	@(negedge clk);
	hsel = 1'b1; haddr = 32'h40028000 | INTR0; hwrite = 1'b1; htrans = 2'b10;
	@(negedge clk);
	hsel = 1'b0; htrans = 2'b00; hwdata = 32'h00800000; pins[5] = 1'b1;
	@(negedge clk);
	rd(INTR0); check(rd_v == 32'h11e11111, "an edge in the cycle of its clear is kept");
	@(negedge clk); pins[5] = 1'b0;
	wr(INTR0, 32'hffffffff);

	// The last pin, and a button: GPIO 31 and GPIO 10.
	wr(INTE3, 32'h80000000);
	wr(INTE1, 32'h00000400);
	@(negedge clk); pins[31] = 1'b1;
	repeat (2) @(negedge clk);
	rd(INTS3); check(rd_v == 32'h80000000 && irq, "GPIO 31's rising edge");
	wr(INTR3, 32'h80000000);
	check(!irq, "cleared");
	@(negedge clk); pins[10] = 1'b0;
	repeat (2) @(negedge clk);
	rd(INTS1); check(rd_v == 32'h00000400 && irq, "GPIO 10's falling edge, the button let go");
	wr(INTR1, 32'h00000400);
	check(!irq, "cleared");
	// Its bounces: each an edge, one bit.
	for (i = 0; i < 4; i = i + 1) begin
		@(negedge clk); pins[10] = 1'b1;
		@(negedge clk); pins[10] = 1'b0;
	end
	repeat (2) @(negedge clk);
	rd(INTR1); check(rd_v == 32'h11111d11, "bounces: both edges kept");
	wr(INTR1, 32'hffffffff);
	wr(INTE1, 32'h0);
	wr(INTE3, 32'h0);

	// INTF raises a pin's interrupt without the pin.
	wr(INTF2, 32'h00000008);
	check(!irq, "INTF alone, not enabled");
	wr(16'h250, 32'h00000008);
	check(irq, "INTF and INTE");
	rd(INTS2); check(rd_v == 32'h00000008, "INTS2 from INTF");
	rd(16'h238); check(rd_v == 32'h11111111, "INTR2 does not show INTF");
	rd(16'h000 + 8 * 16); check(rd_v == 32'h04000000, "GPIO16_STATUS: IRQTOPROC");
	wr(INTF2, 32'h0);
	check(!irq, "INTF cleared");

	// STATUS: what the SoC drives.
	pad_out = 32'h00000004;
	rd(16'h000 + 8 * 2); check(rd_v == 32'h00000200, "GPIO2_STATUS: OUTTOPAD");
	pad_out = 32'h0;

	// What the SoC leaves out reads 0 and keeps nothing.
	wr(16'h200, 32'hffffffff);
	rd(16'h200); check(rd_v == 32'h0, "IRQSUMMARY reads 0");
	wr(16'h290, 32'hffffffff);
	rd(16'h290); check(rd_v == 32'h0, "PROC1_INTE0 reads 0");
	wr(16'h258, 32'hffffffff);
	rd(16'h258); check(rd_v == 32'h0, "PROC0_INTE4, GPIO 32 to 39, reads 0");
	rd(16'h240); check(rd_v == 32'h0, "INTR4 reads 0");
	rd(16'h2d8); check(rd_v == 32'h0, "DORMANT_WAKE_INTE0 reads 0");
	wr(16'h104, 32'h4);
	rd(16'h104); check(rd_v == 32'h0, "GPIO32_CTRL reads 0");
	check(!irq && pwm_sel == 32'h0, "nothing changed by them");

	// With GPIO 2 alone: the others keep nothing.
	second = 1'b1;
	wr(INTE0, 32'hffffffff);
	rd(INTE0); check(rd_v == 32'h00000f00, "PINS: GPIO 2's enables alone kept");
	wr(INTE0, 32'h00000800);
	@(negedge clk); pins[2] = 1'b1; pins[3] = 1'b1;
	repeat (2) @(negedge clk);
	rd(INTR0); check(rd_v == 32'h00000a00, "PINS: GPIO 2's events alone seen");
	check(irq2, "PINS: GPIO 2's interrupt");
	wr(INTR0, 32'h00000800);
	check(!irq2, "PINS: cleared");
	wr(16'h004 + 8 * 3, 32'h4);
	rd(16'h004 + 8 * 3); check(rd_v == 32'h1f, "PINS: GPIO 3 has no function");
	wr(16'h004 + 8 * 2, 32'h4);
	rd(16'h004 + 8 * 2); check(rd_v == 32'h4, "PINS: GPIO 2 keeps its own");
	check(one.pwm_sel == 32'h00000004, "PINS: GPIO 2 alone given to PWM");
	second = 1'b0;

	if (errors == 0)
		$display("ok");
	else begin
		$display("FAIL: %0d errors", errors);
		$fatal;
	end
	$finish(0);
end

endmodule
