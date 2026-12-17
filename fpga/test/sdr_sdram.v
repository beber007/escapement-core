// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// For the benches: a SDR SDRAM of 16 bits, 4 banks of 8192 rows of 512 columns, as the
// board's, in the mode soc_sdram sets only: CAS latency 2, sequential read bursts of 8
// that wrap within their 8 columns, single location writes; with auto precharge or
// PRECHARGE. It
// counts as an error what its datasheet forbids: a command but NOP before 200 us, an
// ACTIVE before PRECHARGE ALL, two AUTO REFRESH and LOAD MODE REGISTER, a mode other than
// 0x223, READ or WRITE to a bank not open, ACTIVE to one open, and spacings shorter than
// tRCD, tRP, tRC, tRAS, tWR (2 clocks), tRFC, tMRD, or refreshes further apart than tREFI. Read data
// is valid from tAC after the clock edge to tOH after the next, X between, so that a
// controller that takes it at the wrong time reads X. With CAS latency 2 the first beat
// is the one to take at the second edge after the READ: it comes out tAC after the first.

`timescale 1ns/1ps

module sdr_sdram #(
	parameter real T_RCD = 20.0, T_RP = 20.0, T_RC = 66.0, T_RAS = 42.0,
	parameter real T_RFC = 66.0, T_AC = 6.0, T_OH = 2.5, T_REFI = 7812.5, T_CK = 53.333,
	parameter real T_POWERUP = 200000.0
) (
	input  wire        clk,
	input  wire        cke,
	input  wire        csn,
	input  wire        rasn,
	input  wire        casn,
	input  wire        wen,
	input  wire [1:0]  ba,
	input  wire [12:0] a,
	input  wire [1:0]  dqm,
	inout  wire [15:0] dq
);

reg [15:0] mem [0:(1<<24)-1];   // {bank, row, column}
integer    errors = 0;

reg        open [0:3];
reg [12:0] row [0:3];
realtime   t_act [0:3], t_pre [0:3];  // last ACTIVE; when the bank is next free to open
realtime   t_ref = 0, t_mrd = 0, t_cmd_ok = 0, t_last_ref = -1;
integer    refs = 0;
reg        pre_all = 0, mode_set = 0;
integer    i;

// A read burst under way: its bank, its column, beats left; its data out after CL.
reg [1:0]  rb_bank;  reg [12:0] rb_row; reg [8:0] rb_col; integer rb_left = 0, rb_wait = 0;
reg        rb_ap;
reg [15:0] dq_out = 16'hz;
assign dq = dq_out;

initial begin
	for (i = 0; i < 4; i = i + 1) begin
		open[i] = 0; t_act[i] = -1000; t_pre[i] = 0;
	end
end

task error(input [8*60-1:0] what);
begin
	if (errors < 10)
		$display("sdram: %0s at %0t", what, $time);
	errors = errors + 1;
end
endtask

wire [3:0] cmd = {csn, rasn, casn, wen};

always @ (posedge clk) begin
	// Read data: out after the first edge past the READ, to be taken at the second (CL 2),
	// then the burst's other beats; DQ let go tOH after the edge that takes the last.
	if (rb_left > 0) begin
		if (rb_wait > 0)
			rb_wait = rb_wait - 1;
		if (rb_wait == 0) begin
			dq_out <= #(T_OH) 16'hxxxx;
			dq_out <= #(T_AC) mem[{rb_bank, rb_row, rb_col}];
			rb_col = {rb_col[8:3], rb_col[2:0] + 3'd1};
			rb_left = rb_left - 1;
			if (rb_left == 0) begin
				dq_out <= #(T_CK + T_OH) 16'hz;
				if (rb_ap) begin
					open[rb_bank] = 0;
					t_pre[rb_bank] = $realtime + T_RP;
				end
			end
		end
	end
	if (!cke && cmd != 4'b0111 && !csn)
		error("a command with CKE low");
	if (!csn && cmd != 4'b0111) begin
		if ($realtime < T_POWERUP)
			error("a command before 200 us");
		if ($realtime < t_ref)
			error("a command within tRFC of AUTO REFRESH");
		if ($realtime < t_mrd)
			error("a command within tMRD of LOAD MODE");
	end
	case (cmd)
	4'b0011: begin   // ACTIVE
		if (!mode_set) error("ACTIVE before the init's end");
		if (open[ba]) error("ACTIVE to an open bank");
		if ($realtime < t_pre[ba]) error("ACTIVE within tRP or tWR+tRP");
		if ($realtime - t_act[ba] < T_RC) error("ACTIVE within tRC");
		open[ba] = 1; row[ba] = a; t_act[ba] = $realtime;
	end
	4'b0101, 4'b0100: begin   // READ, WRITE
		if (!open[ba]) error("READ or WRITE to a closed bank");
		if ($realtime - t_act[ba] < T_RCD) error("READ or WRITE within tRCD");
		if (rb_left > 0 && cmd == 4'b0100)
			error("WRITE during a read burst");
		if (cmd == 4'b0101) begin
			if (rb_left > 0) error("READ during a read burst");
			rb_bank = ba; rb_row = row[ba]; rb_col = a[8:0]; rb_left = 8; rb_wait = 1;
			rb_ap = a[10];
			if (a[10] && $realtime + 8 * T_CK - t_act[ba] < T_RAS)
				error("auto precharge within tRAS");
		end else begin
			// A single location: tWR, 2 clocks, from this edge before an auto precharge.
			if (!dqm[0]) mem[{ba, row[ba], a[8:0]}][7:0] = dq[7:0];
			if (!dqm[1]) mem[{ba, row[ba], a[8:0]}][15:8] = dq[15:8];
			if (a[10]) begin
				if ($realtime - t_act[ba] < T_RAS - 2 * T_CK)
					error("auto precharge within tRAS");
				open[ba] = 0;
				t_pre[ba] = $realtime + 2 * T_CK + T_RP;
			end
		end
	end
	4'b0010: begin   // PRECHARGE
		if (a[10]) begin
			for (i = 0; i < 4; i = i + 1) begin
				open[i] = 0; t_pre[i] = $realtime + T_RP;
			end
			pre_all = 1;
		end else begin
			open[ba] = 0; t_pre[ba] = $realtime + T_RP;
		end
	end
	4'b0001: begin   // AUTO REFRESH
		for (i = 0; i < 4; i = i + 1)
			if (open[i] || $realtime < t_pre[i]) error("AUTO REFRESH with a bank not idle");
		if (!pre_all) error("AUTO REFRESH before PRECHARGE ALL");
		if (mode_set && t_last_ref >= 0 && $realtime - t_last_ref > T_REFI)
			error("refreshes further apart than tREFI");
		t_last_ref = $realtime;
		t_ref = $realtime + T_RFC;
		refs = refs + 1;
	end
	4'b0000: begin   // LOAD MODE REGISTER
		if (refs < 2) error("LOAD MODE before two AUTO REFRESH");
		if (a != 13'h223 || ba != 2'b00) error("a mode other than 0x223");
		mode_set = 1;
		t_mrd = $realtime + 2 * T_CK;
	end
	default: ;
	endcase
end

endmodule
