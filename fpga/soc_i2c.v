// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// An I2C controller with the registers of the RP2350's (Synopsys DW_apb_i2c), at its
// offsets, so that Escapement Forth's examples/i2c.fs and the sensors' examples run on
// the SoC unchanged: a master of 7-bit addresses, the FIFOs of 16 entries, the stop and
// restart bits of IC_DATA_CMD, the bus held while the TX FIFO is empty and no stop has
// ended the transfer, an abort on a missing acknowledge. No slave mode, no 10-bit
// address, no general call, no interrupt line: software polls it.
//
// What the controller does where the databook leaves it open is what a Pico did on the
// bench, as Escapement Forth's model of it records (web/chip_web.c): the settings are
// written only while IC_ENABLE is 0; an abort empties the TX FIFO, which then takes no
// entry until IC_CLR_TX_ABRT is read; a disable during a transfer empties the TX FIFO
// and keeps the bus held; a byte read into a full RX FIFO is lost, RX_OVER set.
//
// The counts of SCL's high and low times are in cycles of the RP2350's clk_sys at 150 MHz,
// whatever the SoC's clock: each of its cycles counts as WEIGHT of them. At 12.5 MHz,
// WEIGHT is 12, and the counts that make 100 kHz on a Pico 2 make 100 kHz here.
//
// held is the controller's bit of RESETS: while it is set, the registers read 0, writes
// are dropped and the controller is at its reset values, as on the RP2350.
//
// The bus lines are open drain: scl_low and sda_low pull a line low, scl_in and sda_in
// read it, synchronised here. SCL is read back before each high time is counted, so a
// slave may stretch the clock.

`default_nettype none

module soc_i2c #(
	parameter WEIGHT = 12
) (
	input  wire        clk,
	input  wire        rst_n,
	input  wire        held,

	input  wire        hsel,
	input  wire [31:0] haddr,
	input  wire        hwrite,
	input  wire [1:0]  htrans,
	input  wire        hready,
	input  wire [31:0] hwdata,
	output wire        hready_resp,
	output wire        hresp,
	output reg  [31:0] hrdata,

	output reg         scl_low,
	output reg         sda_low,
	input  wire        scl_in,
	input  wire        sda_in
);

assign hready_resp = 1'b1;
assign hresp = 1'b0;

localparam IC_CON            = 8'h00;
localparam IC_TAR            = 8'h04;
localparam IC_SAR            = 8'h08;
localparam IC_DATA_CMD       = 8'h10;
localparam IC_SS_SCL_HCNT    = 8'h14;
localparam IC_SS_SCL_LCNT    = 8'h18;
localparam IC_FS_SCL_HCNT    = 8'h1c;
localparam IC_FS_SCL_LCNT    = 8'h20;
localparam IC_INTR_STAT      = 8'h2c;
localparam IC_INTR_MASK      = 8'h30;
localparam IC_RAW_INTR_STAT  = 8'h34;
localparam IC_RX_TL          = 8'h38;
localparam IC_TX_TL          = 8'h3c;
localparam IC_CLR_INTR       = 8'h40;
localparam IC_CLR_RX_UNDER   = 8'h44;
localparam IC_CLR_RX_OVER    = 8'h48;
localparam IC_CLR_TX_OVER    = 8'h4c;
localparam IC_CLR_RD_REQ     = 8'h50;
localparam IC_CLR_TX_ABRT    = 8'h54;
localparam IC_CLR_RX_DONE    = 8'h58;
localparam IC_CLR_ACTIVITY   = 8'h5c;
localparam IC_CLR_STOP_DET   = 8'h60;
localparam IC_CLR_START_DET  = 8'h64;
localparam IC_CLR_GEN_CALL   = 8'h68;
localparam IC_ENABLE         = 8'h6c;
localparam IC_STATUS         = 8'h70;
localparam IC_TXFLR          = 8'h74;
localparam IC_RXFLR          = 8'h78;
localparam IC_SDA_HOLD       = 8'h7c;
localparam IC_TX_ABRT_SOURCE = 8'h80;
localparam IC_SDA_SETUP      = 8'h94;
localparam IC_ENABLE_STATUS  = 8'h9c;
localparam IC_FS_SPKLEN      = 8'ha0;
localparam IC_COMP_PARAM_1   = 8'hf4;
localparam IC_COMP_VERSION   = 8'hf8;
localparam IC_COMP_TYPE      = 8'hfc;

// IC_RAW_INTR_STAT's bits that are kept; TX_EMPTY and RX_FULL are levels, computed
localparam RX_UNDER  = 0;
localparam RX_OVER   = 1;
localparam TX_OVER   = 3;
localparam TX_ABRT   = 6;
localparam ACTIVITY  = 8;
localparam STOP_DET  = 9;
localparam START_DET = 10;
localparam RAW_KEPT  = 13'h074b;   // what IC_CLR_INTR clears

localparam CMD_READ    = 8;
localparam CMD_STOP    = 9;
localparam CMD_RESTART = 10;

localparam ADDR_NOACK   = 0;
localparam TXDATA_NOACK = 3;
localparam USER_ABRT    = 16;

// ----------------------------------------------------------------------------
// The bus: the address phase registered, the access made in the data phase

reg       dp_valid;
reg       dp_write;
reg [7:0] dp_addr;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		dp_valid <= 1'b0;
		dp_write <= 1'b0;
		dp_addr <= 8'h0;
	end else if (hready) begin
		dp_valid <= hsel && htrans[1];
		dp_write <= hwrite;
		dp_addr <= {haddr[7:2], 2'b00};
	end
end

wire wen = dp_valid && dp_write && hready && !held;
wire ren = dp_valid && !dp_write && hready && !held;

// ----------------------------------------------------------------------------
// Settings

reg [10:0] con;
reg [11:0] tar;
reg [9:0]  sar;
reg [15:0] ss_hcnt, ss_lcnt, fs_hcnt, fs_lcnt;
reg [23:0] sda_hold;
reg [7:0]  sda_setup, spklen, rx_tl, tx_tl;
reg [12:0] intr_mask;
reg        enable;      // IC_ENABLE's bit 0, as written
reg        on;          // IC_ENABLE_STATUS: the controller working

wire       off = !enable;
wire       std = con[2:1] == 2'd1;
wire [15:0] hcnt = std ? ss_hcnt : fs_hcnt;
wire [15:0] lcnt = std ? ss_lcnt : fs_lcnt;

// ----------------------------------------------------------------------------
// FIFOs

reg [10:0] tx_mem [0:15];
reg [4:0]  tx_wp, tx_rp;
wire [4:0] tx_count = tx_wp - tx_rp;
wire       tx_empty = tx_count == 5'd0;
wire       tx_full = tx_count == 5'd16;
wire [10:0] tx_head = tx_mem[tx_rp[3:0]];

reg [8:0]  rx_mem [0:15];   // the byte, and bit 8 the first of a read
reg [4:0]  rx_wp, rx_rp;
wire [4:0] rx_count = rx_wp - rx_rp;
wire       rx_empty = rx_count == 5'd0;
wire       rx_full = rx_count == 5'd16;
reg [8:0]  rx_last;          // what a read of an empty RX FIFO gives

reg [12:0] raw;
reg [31:0] abrt_source;
reg        flushed;          // after an abort, until IC_CLR_TX_ABRT is read

wire [12:0] raw_now = raw |
	(on && {3'h0, tx_count} <= tx_tl ? 13'h010 : 13'h0) |
	(on && {3'h0, rx_count} > rx_tl ? 13'h004 : 13'h0);

// ----------------------------------------------------------------------------
// The engine

localparam E_IDLE      = 4'd0;
localparam E_START     = 4'd1;    // SDA low, SCL high: the hold of a start
localparam E_LOW       = 4'd2;    // SCL low: SDA set after the hold
localparam E_RISE      = 4'd3;    // SCL let go, until it reads high
localparam E_HIGH      = 4'd4;    // SCL high
localparam E_BYTE      = 4'd5;    // a byte and its acknowledge done, SCL low
localparam E_NEXT      = 4'd6;    // SCL low, held while the TX FIFO is empty
localparam E_RS_LOW    = 4'd7;    // a restart: SDA let go while SCL is low
localparam E_RS_RISE   = 4'd8;
localparam E_RS_HIGH   = 4'd9;
localparam E_STOP_LOW  = 4'd10;   // a stop: SDA low while SCL is low
localparam E_STOP_RISE = 4'd11;
localparam E_STOP_HIGH = 4'd12;
localparam E_BUF       = 4'd13;   // the bus free after the stop

localparam M_ADDR  = 2'd0;
localparam M_WRITE = 2'd1;
localparam M_READ  = 2'd2;

reg [3:0]  state;
reg [1:0]  mode;
reg        reading;     // the direction of the transfer, as addressed
reg        fresh;       // just addressed: the next entry goes without a restart
reg        first;       // the next byte read is the first after the address
reg        stop_after;  // the entry under way asked for a stop
reg [8:0]  out;         // the bits to send, the first at 8; 1 lets SDA go
reg [8:0]  in;          // the bits read
reg [3:0]  bits;
reg [16:0] tc;          // time in the state, in cycles of 150 MHz
reg        abort_stop;  // an abort asked: a stop once SCL is next low

reg [2:0]  scl_sync, sda_sync;
wire       scl = scl_sync[2];
wire       sda = sda_sync[2];

wire       busy = state != E_IDLE;
wire       stopping = state == E_STOP_LOW || state == E_STOP_RISE ||
                      state == E_STOP_HIGH || state == E_BUF;

// A read's last byte before a stop, a restart or a write is not acknowledged. With the
// TX FIFO empty, the byte is acknowledged and the bus held: an entry written then must
// be another read.
wire read_nack = stop_after || (!tx_empty && (!tx_head[CMD_READ] || tx_head[CMD_RESTART]));

// Register accesses that change the engine's state
wire wr_data   = wen && dp_addr == IC_DATA_CMD && !off && !flushed;
wire wr_enable = wen && dp_addr == IC_ENABLE;
wire rd_data   = ren && dp_addr == IC_DATA_CMD;
wire user_abort = wr_enable && hwdata[1] && !off;

wire [16:0] t_hold = {1'b0, sda_hold[15:0]};

// What a read of a clear register clears
reg [12:0] clr;
always @ (*) begin
	clr = 13'h0;
	if (ren) case (dp_addr)
		IC_CLR_INTR:      clr = RAW_KEPT;
		IC_CLR_RX_UNDER:  clr[RX_UNDER] = 1'b1;
		IC_CLR_RX_OVER:   clr[RX_OVER] = 1'b1;
		IC_CLR_TX_OVER:   clr[TX_OVER] = 1'b1;
		IC_CLR_TX_ABRT:   clr[TX_ABRT] = 1'b1;
		IC_CLR_ACTIVITY:  clr[ACTIVITY] = !busy;
		IC_CLR_STOP_DET:  clr[STOP_DET] = 1'b1;
		IC_CLR_START_DET: clr[START_DET] = 1'b1;
		default:          clr = 13'h0;
	endcase
end

reg       tx_pop, tx_flush, rx_pop;

// A byte read, kept as its acknowledge ends
wire       rx_push = state == E_BYTE && mode == M_READ && !held;
wire [8:0] rx_byte = {first, in[8:1]};

always @ (posedge clk) begin
	if (wr_data && !tx_full)
		tx_mem[tx_wp[3:0]] <= hwdata[10:0];
	if (rx_push && !rx_full)
		rx_mem[rx_wp[3:0]] <= rx_byte;
end

// The engine, and the registers it shares with the bus
always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		scl_sync <= 3'b111;
		sda_sync <= 3'b111;
	end else begin
		scl_sync <= {scl_sync[1:0], scl_in};
		sda_sync <= {sda_sync[1:0], sda_in};
	end
end

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		con <= 11'h065;
		tar <= 12'h055;
		sar <= 10'h055;
		ss_hcnt <= 16'h0028;
		ss_lcnt <= 16'h002f;
		fs_hcnt <= 16'h0006;
		fs_lcnt <= 16'h000d;
		sda_hold <= 24'h000001;
		sda_setup <= 8'h64;
		spklen <= 8'h07;
		intr_mask <= 13'h08ff;
		rx_tl <= 8'h0;
		tx_tl <= 8'h0;
		enable <= 1'b0;
		on <= 1'b0;
		tx_wp <= 5'h0;
		tx_rp <= 5'h0;
		rx_wp <= 5'h0;
		rx_rp <= 5'h0;
		rx_last <= 9'h0;
		raw <= 13'h0;
		abrt_source <= 32'h0;
		flushed <= 1'b0;
		state <= E_IDLE;
		mode <= M_ADDR;
		reading <= 1'b0;
		fresh <= 1'b0;
		first <= 1'b0;
		stop_after <= 1'b0;
		out <= 9'h1ff;
		in <= 9'h0;
		bits <= 4'd0;
		tc <= 17'h0;
		abort_stop <= 1'b0;
		scl_low <= 1'b0;
		sda_low <= 1'b0;
	end else if (held) begin
		con <= 11'h065;
		tar <= 12'h055;
		sar <= 10'h055;
		ss_hcnt <= 16'h0028;
		ss_lcnt <= 16'h002f;
		fs_hcnt <= 16'h0006;
		fs_lcnt <= 16'h000d;
		sda_hold <= 24'h000001;
		sda_setup <= 8'h64;
		spklen <= 8'h07;
		intr_mask <= 13'h08ff;
		rx_tl <= 8'h0;
		tx_tl <= 8'h0;
		enable <= 1'b0;
		on <= 1'b0;
		tx_wp <= 5'h0;
		tx_rp <= 5'h0;
		rx_wp <= 5'h0;
		rx_rp <= 5'h0;
		rx_last <= 9'h0;
		raw <= 13'h0;
		abrt_source <= 32'h0;
		flushed <= 1'b0;
		state <= E_IDLE;
		fresh <= 1'b0;
		first <= 1'b0;
		stop_after <= 1'b0;
		bits <= 4'd0;
		tc <= 17'h0;
		abort_stop <= 1'b0;
		scl_low <= 1'b0;
		sda_low <= 1'b0;
	end else begin
		tx_pop = 1'b0;
		tx_flush = 1'b0;
		rx_pop = 1'b0;
		raw <= raw & ~clr;
		if (clr[TX_ABRT]) begin
			abrt_source <= 32'h0;
			flushed <= 1'b0;
		end

		// Settings, while the controller is off
		if (wen && off) case (dp_addr)
			IC_CON:         con <= hwdata[10:0];
			IC_TAR:         tar <= hwdata[11:0];
			IC_SAR:         sar <= hwdata[9:0];
			IC_SS_SCL_HCNT: ss_hcnt <= hwdata[15:0];
			IC_SS_SCL_LCNT: ss_lcnt <= hwdata[15:0];
			IC_FS_SCL_HCNT: fs_hcnt <= hwdata[15:0];
			IC_FS_SCL_LCNT: fs_lcnt <= hwdata[15:0];
			IC_SDA_HOLD:    sda_hold <= hwdata[23:0];
			IC_SDA_SETUP:   sda_setup <= hwdata[7:0];
			IC_FS_SPKLEN:   spklen <= hwdata[7:0];
			default: ;
		endcase
		if (wen) case (dp_addr)
			IC_INTR_MASK: intr_mask <= hwdata[12:0];
			IC_RX_TL:     rx_tl <= hwdata[7:0];
			IC_TX_TL:     tx_tl <= hwdata[7:0];
			default: ;
		endcase

		if (wr_data && tx_full)
			raw[TX_OVER] <= 1'b1;
		if (rd_data) begin
			if (rx_empty)
				raw[RX_UNDER] <= 1'b1;
			else
				rx_pop = 1'b1;
		end

		tc <= tc + WEIGHT[16:0];

		case (state)
		E_IDLE: begin
			scl_low <= 1'b0;
			sda_low <= 1'b0;
			if (on && enable && !flushed && !tx_empty) begin
				raw[START_DET] <= 1'b1;
				raw[ACTIVITY] <= 1'b1;
				reading <= tx_head[CMD_READ];
				sda_low <= 1'b1;
				tc <= 17'h0;
				state <= E_START;
			end
		end
		E_START: if (tc >= {1'b0, hcnt}) begin
			scl_low <= 1'b1;
			out <= {tar[6:0], reading, 1'b1};
			mode <= M_ADDR;
			bits <= 4'd0;
			tc <= 17'h0;
			state <= E_LOW;
		end
		E_LOW: if (abort_stop) begin
			tc <= 17'h0;
			state <= E_STOP_LOW;
		end else begin
			// A read's acknowledge, decided as it goes out: none for its last byte, before
			// a stop, a restart or a write, which must find SDA free.
			if (tc >= t_hold)
				sda_low <= mode == M_READ && bits == 4'd8 ? !read_nack : !out[8];
			if (tc >= {1'b0, lcnt} && tc >= t_hold) begin
				scl_low <= 1'b0;
				state <= E_RISE;
			end
		end
		E_RISE: begin
			tc <= 17'h0;
			if (scl)
				state <= E_HIGH;
		end
		E_HIGH: if (tc >= {1'b0, hcnt}) begin
			in <= {in[7:0], sda};
			out <= {out[7:0], 1'b1};
			scl_low <= 1'b1;
			bits <= bits + 4'd1;
			tc <= 17'h0;
			state <= bits == 4'd8 ? E_BYTE : E_LOW;
		end
		E_BYTE: begin
			tc <= 17'h0;
			if (abort_stop) begin
				state <= E_STOP_LOW;
			end else if (mode == M_ADDR) begin
				if (in[0]) begin
					abrt_source <= (32'h1 << ADDR_NOACK) | {4'h0, tx_count, 23'h0};
					tx_flush = 1'b1;
					raw[TX_ABRT] <= 1'b1;
					flushed <= 1'b1;
					state <= E_STOP_LOW;
				end else begin
					fresh <= 1'b1;
					first <= reading;
					state <= E_NEXT;
				end
			end else if (mode == M_WRITE && in[0]) begin
				abrt_source <= (32'h1 << TXDATA_NOACK) | {4'h0, tx_count, 23'h0};
				tx_flush = 1'b1;
				raw[TX_ABRT] <= 1'b1;
				flushed <= 1'b1;
				state <= E_STOP_LOW;
			end else begin
				if (mode == M_READ)
					first <= 1'b0;
				state <= stop_after ? E_STOP_LOW : E_NEXT;
			end
		end
		E_NEXT: begin
			tc <= 17'h0;
			if (abort_stop) begin
				state <= E_STOP_LOW;
			end else if (!tx_empty && !flushed) begin
				if (!fresh && (tx_head[CMD_READ] != reading || tx_head[CMD_RESTART])) begin
					reading <= tx_head[CMD_READ];
					state <= E_RS_LOW;
				end else begin
					tx_pop = 1'b1;
					fresh <= 1'b0;
					stop_after <= tx_head[CMD_STOP];
					mode <= tx_head[CMD_READ] ? M_READ : M_WRITE;
					// A read acknowledges each byte but the last before a stop
					out <= tx_head[CMD_READ] ? {8'hff, tx_head[CMD_STOP]} : {tx_head[7:0], 1'b1};
					bits <= 4'd0;
					state <= E_LOW;
				end
			end
		end
		E_RS_LOW: if (abort_stop) begin
			tc <= 17'h0;
			state <= E_STOP_LOW;
		end else begin
			if (tc >= t_hold)
				sda_low <= 1'b0;
			if (tc >= {1'b0, lcnt} && tc >= t_hold) begin
				scl_low <= 1'b0;
				state <= E_RS_RISE;
			end
		end
		E_RS_RISE: begin
			tc <= 17'h0;
			if (scl)
				state <= E_RS_HIGH;
		end
		E_RS_HIGH: if (tc >= {1'b0, hcnt}) begin
			sda_low <= 1'b1;
			tc <= 17'h0;
			state <= E_START;
		end
		E_STOP_LOW: begin
			abort_stop <= 1'b0;
			if (tc >= t_hold)
				sda_low <= 1'b1;
			if (tc >= {1'b0, lcnt} && tc >= t_hold) begin
				scl_low <= 1'b0;
				state <= E_STOP_RISE;
			end
		end
		E_STOP_RISE: begin
			tc <= 17'h0;
			if (scl)
				state <= E_STOP_HIGH;
		end
		E_STOP_HIGH: if (tc >= {1'b0, hcnt}) begin
			sda_low <= 1'b0;
			tc <= 17'h0;
			state <= E_BUF;
		end
		E_BUF: if (tc >= {1'b0, lcnt}) begin
			raw[STOP_DET] <= 1'b1;
			stop_after <= 1'b0;
			state <= E_IDLE;
			if (!enable) begin
				on <= 1'b0;
				tx_flush = 1'b1;
				rx_rp <= rx_wp;
				raw <= 13'h0;
				abrt_source <= 32'h0;
				flushed <= 1'b0;
			end
		end
		default: state <= E_IDLE;
		endcase

		// IC_ENABLE: on at once; off at once when idle, else the TX FIFO emptied and the
		// bus kept until a stop. An abort asked ends the transfer with a stop.
		if (wr_enable) begin
			enable <= hwdata[0];
			if (hwdata[0]) begin
				on <= 1'b1;
			end else if (!busy) begin
				on <= 1'b0;
				tx_flush = 1'b1;
				rx_rp <= rx_wp;
				raw <= 13'h0;
				abrt_source <= 32'h0;
				flushed <= 1'b0;
			end else if (!stopping) begin
				tx_flush = 1'b1;
			end
			if (user_abort) begin
				abrt_source <= (32'h1 << USER_ABRT) | {4'h0, tx_count, 23'h0};
				tx_flush = 1'b1;
				raw[TX_ABRT] <= 1'b1;
				flushed <= 1'b1;
				// The stop waits for SCL to be low: pulling SDA down while it is high would
				// be a start.
				if (busy && !stopping)
					abort_stop <= 1'b1;
			end
		end

		if (rx_push) begin
			if (rx_full)
				raw[RX_OVER] <= 1'b1;
			else
				rx_wp <= rx_wp + 5'd1;
		end
		if (rx_pop) begin
			rx_rp <= rx_rp + 5'd1;
			rx_last <= rx_mem[rx_rp[3:0]];
		end
		if (tx_flush)
			tx_rp <= tx_wp;
		else begin
			if (wr_data && !tx_full)
				tx_wp <= tx_wp + 5'd1;
			if (tx_pop)
				tx_rp <= tx_rp + 5'd1;
		end
	end
end

// ----------------------------------------------------------------------------
// Reads

wire [8:0] rx_head = rx_mem[rx_rp[3:0]];

always @ (*) begin
	hrdata = 32'h0;
	if (ren) case (dp_addr)
		IC_CON:            hrdata = {21'h0, con};
		IC_TAR:            hrdata = {20'h0, tar};
		IC_SAR:            hrdata = {22'h0, sar};
		IC_DATA_CMD:       hrdata = rx_empty ? {20'h0, rx_last[8], 3'h0, rx_last[7:0]} :
		                                       {20'h0, rx_head[8], 3'h0, rx_head[7:0]};
		IC_SS_SCL_HCNT:    hrdata = {16'h0, ss_hcnt};
		IC_SS_SCL_LCNT:    hrdata = {16'h0, ss_lcnt};
		IC_FS_SCL_HCNT:    hrdata = {16'h0, fs_hcnt};
		IC_FS_SCL_LCNT:    hrdata = {16'h0, fs_lcnt};
		IC_INTR_STAT:      hrdata = {19'h0, raw_now & intr_mask};
		IC_INTR_MASK:      hrdata = {19'h0, intr_mask};
		IC_RAW_INTR_STAT:  hrdata = {19'h0, raw_now};
		IC_RX_TL:          hrdata = {24'h0, rx_tl};
		IC_TX_TL:          hrdata = {24'h0, tx_tl};
		IC_CLR_INTR:       hrdata = {31'h0, |(raw & RAW_KEPT)};
		IC_CLR_RX_UNDER:   hrdata = {31'h0, raw[RX_UNDER]};
		IC_CLR_RX_OVER:    hrdata = {31'h0, raw[RX_OVER]};
		IC_CLR_TX_OVER:    hrdata = {31'h0, raw[TX_OVER]};
		IC_CLR_RD_REQ:     hrdata = 32'h0;
		IC_CLR_TX_ABRT:    hrdata = {31'h0, raw[TX_ABRT]};
		IC_CLR_RX_DONE:    hrdata = 32'h0;
		IC_CLR_ACTIVITY:   hrdata = {31'h0, busy || raw[ACTIVITY]};
		IC_CLR_STOP_DET:   hrdata = {31'h0, raw[STOP_DET]};
		IC_CLR_START_DET:  hrdata = {31'h0, raw[START_DET]};
		IC_CLR_GEN_CALL:   hrdata = 32'h0;
		IC_ENABLE:         hrdata = {31'h0, enable};
		IC_STATUS:         hrdata = {26'h0, busy, rx_full, !rx_empty, tx_empty, !tx_full, busy};
		IC_TXFLR:          hrdata = {27'h0, tx_count};
		IC_RXFLR:          hrdata = {27'h0, rx_count};
		IC_SDA_HOLD:       hrdata = {8'h0, sda_hold};
		IC_TX_ABRT_SOURCE: hrdata = abrt_source;
		IC_SDA_SETUP:      hrdata = {24'h0, sda_setup};
		IC_ENABLE_STATUS:  hrdata = {31'h0, on};
		IC_FS_SPKLEN:      hrdata = {24'h0, spklen};
		IC_COMP_PARAM_1:   hrdata = 32'h000f0fee;
		IC_COMP_VERSION:   hrdata = 32'h3230312a;
		IC_COMP_TYPE:      hrdata = 32'h44570140;
		default:           hrdata = 32'h0;
	endcase
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
