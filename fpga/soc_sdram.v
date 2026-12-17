// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The board's SDRAM, 32 MiB at 0x11000000, where the RP2350 puts the PSRAM of its QMI's
// second window: a SDR SDRAM of 16 bits, 4 banks of 8192 rows of 512 columns (IS42S16160
// and its like; a part of 1024 columns is used as one of 512), behind a cache.
//
// The cache: 4 KiB in block RAM, direct mapped, 256 lines of 16 bytes, for both cores
// (it sits behind their arbiter, so they see one memory). A read that hits takes one
// cycle, as the SRAM; one that misses reads the line from the SDRAM, a burst of 8 that
// begins at the word asked, which comes back first, the rest of the line following while
// the bus goes on. Writes go to the SDRAM at once (write through), and into the cache if
// their line is there (no allocate): nothing is ever dirty. Byte address bits 3:2 are the
// word in the line, 11:4 the line, 24:12 the tag.
//
// The SDRAM, closed page: each access opens its row (ACTIVE) and closes it (auto
// precharge), so it takes the same time whatever came before, but for a refresh that may
// come first. Byte address bits 9:1 are the column, 11:10 the bank, 24:12 the row. The
// mode: CAS latency 2, bursts of 8 to read, single words to write; a word's write is two
// WRITE commands, a halfword each, bytes through DQM.
//
// At 18.75 MHz: a read's data phase is 1 cycle on a hit, 6 on a miss, ACTIVE in the
// second; the line is in 5 cycles more. A write's is one cycle if the SDRAM is free; the
// SDRAM then needs some 4 cycles before the next ACTIVE, which a miss or a write waits
// for, not a hit. Every REFRESH_US a refresh comes before any access to the SDRAM, 4
// cycles. At reset the SDRAM is initialised as JEDEC asks: 200 us of NOP, PRECHARGE ALL,
// 8 AUTO REFRESH, LOAD MODE REGISTER; the cache's lines are made invalid meanwhile, and
// an access waits.
//
// A lookup reads the tags and the data in the address phase, so that a hit answers in
// the data phase's first cycle. It waits a cycle when the write just before updates the
// same word in that cycle, and until the end of a line's fill: the fill writes the tag
// last, and nothing reads the line before.
//
// The pins are registered here, the SDRAM's clock inverted in top.v, so the SDRAM takes
// each command and its write data in the middle of the cycle they go out in. A beat of
// read data comes out of the SDRAM at most 6 ns (tAC) after the SDRAM edge before the
// one CAS latency 2 names, and is taken at the SoC's next edge, half a cycle later: at
// 18.75 MHz 26.7 ns less 6 ns and the pins' and the board's delays. The board showed
// it, 2026-12-17: a beat taken a cycle later, at the SDRAM's own edge, is the next one.
// Timings for the SoC's clocks up to some 25 MHz, where that half cycle runs out; the
// counts come from KHZ.
//
// AHB-Lite slave on the memory bus; never ERROR. hrdata is 0 outside its data phase.

`default_nettype none

module soc_sdram #(
	parameter KHZ = 18750,
	parameter REFRESH_US = 7     // 8192 refreshes in 64 ms ask for one each 7.8 us
) (
	input  wire        clk,
	input  wire        rst_n,

	input  wire        hsel,
	input  wire [31:0] haddr,
	input  wire        hwrite,
	input  wire [2:0]  hsize,
	input  wire [1:0]  htrans,
	input  wire        hready,
	input  wire [31:0] hwdata,
	output wire        hready_resp,
	output wire        hresp,
	output wire [31:0] hrdata,

	output reg         sd_cke,
	output reg         sd_csn,
	output reg         sd_rasn,
	output reg         sd_casn,
	output reg         sd_wen,
	output reg  [1:0]  sd_ba,
	output reg  [12:0] sd_a,
	output reg  [1:0]  sd_dqm,
	output reg  [15:0] sd_dq_o,
	output reg         sd_dq_oe,
	input  wire [15:0] sd_dq_i
);

localparam INIT_CYCLES = KHZ / 5 + 64;              // 200 us and some
localparam REF_CYCLES  = KHZ * REFRESH_US / 1000;
localparam T_RP  = 2;    // PRECHARGE ALL to the next command, >= 20 ns
localparam T_RFC = 4;    // REFRESH to the next, >= 66 ns
localparam T_MRD = 2;
localparam T_DAL = 2;    // after a write's last data, before ACTIVE or REFRESH: with the
                         // cycle the counter starts in, 4 clocks for tWR (2) and tRP
localparam MODE  = 13'h223;   // single location writes, CAS latency 2, sequential, burst 8

// Commands: {CS#, RAS#, CAS#, WE#}.
localparam C_NOP = 4'b0111, C_ACT = 4'b0011, C_READ = 4'b0101, C_WRITE = 4'b0100,
           C_PRE = 4'b0010, C_REF = 4'b0001, C_MRS = 4'b0000;

localparam S_INIT = 3'd0, S_IDLE = 3'd1, S_RCD = 3'd2, S_WR2 = 3'd3, S_WR3 = 3'd4,
           S_R1 = 3'd5, S_FILL = 3'd6;

assign hresp = 1'b0;

function [3:0] bytes_of;
	input [2:0] size;
	input [1:0] a;
begin
	bytes_of = size == 3'd0 ? 4'b0001 << a :
	           size == 3'd1 ? 4'b0011 << {a[1], 1'b0} : 4'b1111;
end
endfunction

wire take = hsel && htrans[1] && hready;

reg  [2:0]  state;
reg  [12:0] wait_n;     // cycles before the next command, in S_INIT and S_IDLE
reg  [3:0]  init_step;
reg  [8:0]  clear;      // the next line to make invalid, in S_INIT; 256 once done
reg  [8:0]  ref_count;
reg         ref_due;

// The access in its data phase.
reg         dp;
reg  [24:0] a_addr;
reg         a_write;
reg  [3:0]  a_bytes;
reg  [31:0] wbuf;       // the write's data, as the data phase's first cycle gave it
reg         first;      // the data phase's first cycle
reg         lk_due;     // its lookup yet to be made
reg         lk_q;       // made in the cycle before: the RAMs' outputs are its
reg         w_sd, w_c;  // a write taken by the SDRAM, and seen by the cache
reg         sdq;        // an access waiting for the SDRAM
reg         crit;       // a miss's word is in rd_word

// The write in the SDRAM, and the line in its fill.
reg  [15:0] d1;
reg  [1:0]  d1m;
reg  [7:0]  f_line;
reg  [1:0]  f_word;
reg  [12:0] f_tag;
reg  [2:0]  beat;
reg  [15:0] lo;
reg  [31:0] rd_word;

// The cache's RAMs: written in one port, read in the other; their outputs are registered.
reg  [31:0] dmem [0:1023];
reg  [13:0] tmem [0:255];   // valid, tag
reg  [31:0] data_q;
reg  [13:0] tag_q;

wire        filling = state == S_R1 || state == S_FILL;
wire        lk_busy = state == S_INIT || filling;
wire [31:0] wdata = first ? hwdata : wbuf;
wire        hit = tag_q[13] && tag_q[12:0] == a_addr[24:12];
wire        upd = lk_q && a_write && hit;           // a write's word into its line
wire        lk_bus = take && !lk_busy && !(upd && a_addr[11:2] == haddr[11:2]);
wire        lk_late = lk_due && !lk_busy;
wire [24:0] lk_addr = lk_bus ? haddr[24:0] : a_addr;
wire        miss_now = lk_q && !a_write && !hit;
wire        w_sd_now = state == S_RCD && a_write;
wire        rd_now = crit || lk_q && !a_write && hit;

wire        sd_want = sdq || miss_now || take && hwrite;
wire [24:0] go_addr = sdq || miss_now ? a_addr : haddr[24:0];
wire        free = state == S_IDLE && wait_n == 13'd0;
wire        begin_now = free && !ref_due && sd_want;

assign hready_resp = !dp || (a_write ? (w_sd || w_sd_now) && (w_c || lk_q) : rd_now);
assign hrdata = dp && rd_now ? (crit ? rd_word : data_q) : 32'h0;

// The RAMs' write ports: a fill's words, a write's update; the tags at a fill's last beat,
// and cleared at reset.
wire        fill_w = state == S_FILL && beat[0];
wire [9:0]  dwa = fill_w ? {f_line, f_word + beat[2:1]} : a_addr[11:2];
wire [31:0] dwd = fill_w ? {sd_dq_i, lo} : wdata;
wire [3:0]  dwe = fill_w ? 4'b1111 : upd ? a_bytes : 4'b0000;
wire        twe = state == S_INIT && !clear[8] || state == S_FILL && beat == 3'd7;
wire [7:0]  twa = state == S_INIT ? clear[7:0] : f_line;
wire [13:0] twd = state == S_INIT ? 14'h0 : {1'b1, f_tag};

always @ (posedge clk) begin
	if (dwe[0]) dmem[dwa][7:0] <= dwd[7:0];
	if (dwe[1]) dmem[dwa][15:8] <= dwd[15:8];
	if (dwe[2]) dmem[dwa][23:16] <= dwd[23:16];
	if (dwe[3]) dmem[dwa][31:24] <= dwd[31:24];
	data_q <= dmem[lk_addr[11:2]];
end

always @ (posedge clk) begin
	if (twe)
		tmem[twa] <= twd;
	tag_q <= tmem[lk_addr[11:4]];
end

task command(input [3:0] c);
	{sd_csn, sd_rasn, sd_casn, sd_wen} <= c;
endtask

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		state <= S_INIT;
		wait_n <= INIT_CYCLES;
		init_step <= 4'd0;
		clear <= 9'd0;
		ref_count <= 9'd0;
		ref_due <= 1'b0;
		dp <= 1'b0;
		a_addr <= 25'h0;
		a_write <= 1'b0;
		a_bytes <= 4'h0;
		wbuf <= 32'h0;
		first <= 1'b0;
		lk_due <= 1'b0;
		lk_q <= 1'b0;
		w_sd <= 1'b0;
		w_c <= 1'b0;
		sdq <= 1'b0;
		crit <= 1'b0;
		d1 <= 16'h0;
		d1m <= 2'b00;
		f_line <= 8'h0;
		f_word <= 2'd0;
		f_tag <= 13'h0;
		beat <= 3'd0;
		lo <= 16'h0;
		rd_word <= 32'h0;
		sd_cke <= 1'b0;
		{sd_csn, sd_rasn, sd_casn, sd_wen} <= C_NOP;
		sd_ba <= 2'b00;
		sd_a <= 13'h0;
		sd_dqm <= 2'b11;
		sd_dq_o <= 16'h0;
		sd_dq_oe <= 1'b0;
	end else begin
		sd_cke <= 1'b1;
		command(C_NOP);
		if (wait_n != 13'd0)
			wait_n <= wait_n - 13'd1;
		if (state == S_INIT && !clear[8])
			clear <= clear + 9'd1;

		if (ref_count == REF_CYCLES - 1) begin
			ref_count <= 9'd0;
			ref_due <= 1'b1;
		end else
			ref_count <= ref_count + 9'd1;

		// The access of the data phase to come; and once it has its data, none. HWDATA is
		// taken in its first cycle: a core reset in a later one would give 0.
		first <= take;
		if (first)
			wbuf <= hwdata;
		lk_q <= lk_bus || lk_late;
		if (take) begin
			dp <= 1'b1;
			a_addr <= haddr[24:0];
			a_write <= hwrite;
			a_bytes <= bytes_of(hsize, haddr[1:0]);
			lk_due <= !lk_bus;
			w_sd <= 1'b0;
			w_c <= 1'b0;
			crit <= 1'b0;
		end else begin
			if (hready) begin
				dp <= 1'b0;
				crit <= 1'b0;
			end
			if (lk_late)
				lk_due <= 1'b0;
			if (w_sd_now)
				w_sd <= 1'b1;
			if (lk_q && a_write)
				w_c <= 1'b1;
		end
		if (begin_now)
			sdq <= 1'b0;
		else if (miss_now || take && hwrite)
			sdq <= 1'b1;

		case (state)
		S_INIT: if (wait_n == 13'd0) begin
			init_step <= init_step + 4'd1;
			if (init_step == 4'd0) begin
				command(C_PRE);
				sd_a[10] <= 1'b1;   // all banks
				wait_n <= T_RP - 1;
			end else if (init_step <= 4'd8) begin
				command(C_REF);
				wait_n <= T_RFC - 1;
			end else begin
				command(C_MRS);
				sd_ba <= 2'b00;
				sd_a <= MODE;
				wait_n <= T_MRD - 1;
				state <= S_IDLE;
			end
		end
		S_IDLE: if (wait_n == 13'd0) begin
			if (ref_due) begin
				command(C_REF);
				ref_due <= 1'b0;
				wait_n <= T_RFC - 1;
			end else if (sd_want) begin
				command(C_ACT);
				sd_ba <= go_addr[11:10];
				sd_a <= go_addr[24:12];
				state <= S_RCD;
			end
		end
		S_RCD: begin
			sd_ba <= a_addr[11:10];
			if (a_write) begin
				// A10 low: the second WRITE closes the row.
				sd_a <= {2'b00, 1'b0, 1'b0, a_addr[9:2], 1'b0};
				command(C_WRITE);
				sd_dq_o <= wdata[15:0];
				sd_dqm <= ~a_bytes[1:0];
				sd_dq_oe <= 1'b1;
				d1 <= wdata[31:16];
				d1m <= ~a_bytes[3:2];
				state <= S_WR2;
			end else begin
				// The word asked first; the burst wraps within its line.
				sd_a <= {2'b00, 1'b1, 1'b0, a_addr[9:2], 1'b0};   // A10: auto precharge
				command(C_READ);
				sd_dqm <= 2'b00;
				f_line <= a_addr[11:4];
				f_word <= a_addr[3:2];
				f_tag <= a_addr[24:12];
				state <= S_R1;
			end
		end
		S_WR2: begin
			sd_a[10] <= 1'b1;
			sd_a[0] <= 1'b1;
			command(C_WRITE);
			sd_dq_o <= d1;
			sd_dqm <= d1m;
			state <= S_WR3;
		end
		S_WR3: begin
			sd_dq_oe <= 1'b0;
			sd_dqm <= 2'b11;
			wait_n <= T_DAL;
			state <= S_IDLE;
		end
		// CAS latency 2: the SDRAM, clocked half a cycle late, sends each beat tAC after
		// the edge before the one meant to take it, here in the middle of each S_FILL.
		S_R1: begin
			beat <= 3'd0;
			state <= S_FILL;
		end
		S_FILL: begin
			beat <= beat + 3'd1;
			if (!beat[0])
				lo <= sd_dq_i;
			if (beat == 3'd1) begin
				rd_word <= {sd_dq_i, lo};
				crit <= 1'b1;
			end
			if (beat == 3'd7) begin
				sd_dqm <= 2'b11;
				state <= S_IDLE;
			end
		end
		default: state <= S_IDLE;
		endcase
	end
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
