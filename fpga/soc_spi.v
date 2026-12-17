// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// A SPI controller with the registers of the RP2350's, an Arm PL022, at its offsets,
// as much of it as the pico-sdk's spi_init, spi_set_baudrate, spi_set_format and
// spi_write_read_blocking use: a master of Motorola frames of 4 to 16 bits, in the four
// modes, the most significant bit first, with FIFOs of 8 frames each way. Neither
// Escapement nor Escapement Forth uses it today. Software polls it: it has no
// interrupt line, as the I2C controllers.
//
//   0x00 SSPCR0   3:0 DSS, a frame's bits less one; 6 SPO, the clock's level at rest;
//                 7 SPH, 0 to sample on the clock's first edge, 1 on its second; 15:8
//                 SCR. 5:4 FRF is kept: the frames are Motorola's whatever it says
//   0x04 SSPCR1   0 LBM, the output looped to the input inside; 1 SSE, enabled. 2 MS
//                 and 3 SOD are kept and do nothing
//   0x08 SSPDR    a write queues a frame to send, a read takes the oldest received
//   0x0c SSPSR    0 TFE, 1 TNF, 2 RNE, 3 RFF, the FIFOs' states; 4 BSY, a frame under
//                 way or waiting
//   0x10 SSPCPSR  7:1 of CPSDVSR, which is even
//   0x14 SSPIMSC, 0x18 SSPRIS, 0x1c SSPMIS: 0 ROR, a frame came on a full receive
//                 FIFO, and was lost; 2 RX, the receive FIFO half full or more; 3 TX,
//                 the transmit FIFO half empty or more. 1 RT, the receive timeout,
//                 reads 0
//   0x20 SSPICR   a write of bit 0 clears ROR
//   0x24 SSPDMACR kept, does nothing
//
// A bit takes CPSDVSR * (1 + SCR) cycles of the SoC's clock, where the RP2350 counts
// its clk_peri: software works the divisors out from the clock it runs on, as for the
// UART. A CPSDVSR of 0 counts as 2.
//
// The lines, as the PL022's reference manual draws them (Arm DDI 0194), not as
// measured on a Pico. csn falls half a bit before the clock's first edge and rises
// half a bit after its last. With SPH 0 it rises between any two frames, for half a
// bit; with SPH 1 it stays low while another frame waits, and the clock goes on. A
// device that wants its select held over several frames in mode 0 takes a GPIO.
//
// rx is sampled on the clock's sampling edge by one register, not through a
// synchroniser: the device answers the controller's own clock, half a bit after the
// edge that had it change its line. Two registers more would read the bit before, at
// the fastest rates.
//
// held is the controller's bit of RESETS: while it is set the registers are at their
// reset values, read 0 and drop writes, as on the RP2350.
//
// Left out: slave mode, the TI and Microwire frames, the receive timeout, DMA, the
// identification registers at 0xfe0. Any other offset reads 0.
//
// The RP2350's atomic aliases on SSPCR0, SSPCR1, SSPCPSR, SSPIMSC and SSPDMACR, as
// soc_chip; through an alias SSPDR and SSPICR drop a write. AHB-Lite slave, zero wait
// states; hsel covers the controller's 16 KiB.

`default_nettype none

module soc_spi (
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

	output wire        sck,
	output wire        tx,
	output reg         csn,
	input  wire        rx
);

assign hready_resp = 1'b1;
assign hresp = 1'b0;

// ----------------------------------------------------------------------------
// The bus: the address phase registered, the access made in the data phase

reg        dp_valid;
reg        dp_write;
reg [13:0] dp_addr;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		dp_valid <= 1'b0;
		dp_write <= 1'b0;
		dp_addr <= 14'h0;
	end else if (hready) begin
		dp_valid <= hsel && htrans[1];
		dp_write <= hwrite;
		dp_addr <= haddr[13:0];
	end
end

wire [1:0]  alias = dp_addr[13:12];
wire [11:0] reg_off = dp_addr[11:0];

localparam A_CR0   = 12'h000;
localparam A_CR1   = 12'h004;
localparam A_DR    = 12'h008;
localparam A_SR    = 12'h00c;
localparam A_CPSR  = 12'h010;
localparam A_IMSC  = 12'h014;
localparam A_RIS   = 12'h018;
localparam A_MIS   = 12'h01c;
localparam A_ICR   = 12'h020;
localparam A_DMACR = 12'h024;

// HREADY too: a data phase stretched by another slave or master acts once, at its end.
wire wen = dp_valid && dp_write && hready && !held;
wire ren = dp_valid && !dp_write && hready && !held;

function [31:0] aliased(input [31:0] old, input [31:0] value, input [1:0] how);
	case (how)
		2'd1:    aliased = old ^ value;
		2'd2:    aliased = old | value;
		2'd3:    aliased = old & ~value;
		default: aliased = value;
	endcase
endfunction

reg [15:0] cr0;
reg [3:0]  cr1;
reg [6:0]  cpsr;       // CPSDVSR's bits 7:1
reg [3:0]  imsc;
reg [1:0]  dmacr;

// The registers are reset on the clock, by the reset and by RESETS' bit alike: one
// reset input a flip-flop, where a reset of each kind would cost logic before each.
wire reset = !rst_n || held;

always @ (posedge clk) begin
	if (reset) begin
		cr0 <= 16'h0;
		cr1 <= 4'h0;
		cpsr <= 7'h0;
		imsc <= 4'h0;
		dmacr <= 2'h0;
	end else if (wen) begin
		case (reg_off)
			A_CR0:   cr0 <= aliased({16'h0, cr0}, hwdata, alias);
			A_CR1:   cr1 <= aliased({28'h0, cr1}, hwdata, alias);
			A_CPSR:  cpsr <= aliased({24'h0, cpsr, 1'b0}, hwdata, alias) >> 1;
			A_IMSC:  imsc <= aliased({28'h0, imsc}, hwdata, alias);
			A_DMACR: dmacr <= aliased({30'h0, dmacr}, hwdata, alias);
			default: ;
		endcase
	end
end

wire [3:0] dss = cr0[3:0];
wire       spo = cr0[6];
wire       sph = cr0[7];
wire [7:0] scr = cr0[15:8];
wire       lbm = cr1[0];
wire       sse = cr1[1];

// ----------------------------------------------------------------------------
// The FIFOs

reg  [15:0] tx_mem [0:7];
reg  [15:0] rx_mem [0:7];
reg  [3:0]  tx_wp, tx_rp, rx_wp, rx_rp;
wire [3:0]  tx_level = tx_wp - tx_rp;
wire [3:0]  rx_level = rx_wp - rx_rp;
wire        tx_empty = tx_level == 4'd0, tx_full = tx_level[3];
wire        rx_empty = rx_level == 4'd0, rx_full = rx_level[3];

wire wr_dr = wen && reg_off == A_DR && alias == 2'd0 && !tx_full;
wire rd_dr = ren && reg_off == A_DR && alias == 2'd0 && !rx_empty;

// ----------------------------------------------------------------------------
// The frames. The clock's edges are half a bit apart; of a frame's, numbered from 0,
// those that sample are the even ones with SPH 0, the odd ones with SPH 1, and the
// others shift the next bit out.

localparam IDLE = 2'd0, RUN = 2'd1, TRAIL = 2'd2, GAP = 2'd3;

reg [1:0]  state;
reg [4:0]  edges;      // the edges of this frame so far
reg        active;     // the clock away from its level at rest
reg [15:0] txs, rxs;
reg [6:0]  pre;
reg [7:0]  post;
reg        ror;

wire [6:0] pre_top = cpsr == 7'd0 ? 7'd0 : cpsr - 7'd1;
wire       half = state != IDLE && pre == 7'd0 && post == 8'd0;

wire        take = sse && !tx_empty;
wire [15:0] next = tx_mem[tx_rp[2:0]] << (4'd15 - dss);
wire        level = lbm ? txs[15] : rx;
wire        sample = sph ? edges[0] : !edges[0];
wire        last = edges == {dss, 1'b1};
wire [15:0] got = (sph ? {rxs[14:0], level} : rxs) & (16'hffff >> (4'd15 - dss));
wire        go_on = sph && take;     // another frame, the select held
wire        start = state == IDLE && take || state == TRAIL && half && go_on;
wire        done = state == RUN && half && last;

assign sck = spo ^ active;
assign tx = txs[15];

always @ (posedge clk) begin
	if (wr_dr)
		tx_mem[tx_wp[2:0]] <= hwdata[15:0];
	if (done && !rx_full)
		rx_mem[rx_wp[2:0]] <= got;
end

always @ (posedge clk) begin
	if (reset) begin
		tx_wp <= 4'd0; tx_rp <= 4'd0;
		rx_wp <= 4'd0; rx_rp <= 4'd0;
		state <= IDLE;
		edges <= 5'd0;
		active <= 1'b0;
		txs <= 16'h0;
		rxs <= 16'h0;
		pre <= 7'd0;
		post <= 8'd0;
		ror <= 1'b0;
		csn <= 1'b1;
	end else begin
		if (wr_dr)
			tx_wp <= tx_wp + 4'd1;
		if (rd_dr)
			rx_rp <= rx_rp + 4'd1;
		if (done && !rx_full)
			rx_wp <= rx_wp + 4'd1;
		if (done && rx_full)
			ror <= 1'b1;
		else if (wen && reg_off == A_ICR && alias == 2'd0 && hwdata[0])
			ror <= 1'b0;

		// Half a bit: CPSDVSR / 2 cycles, 1 + SCR times.
		if (state == IDLE || half) begin
			pre <= pre_top;
			post <= scr;
		end else if (pre != 7'd0) begin
			pre <= pre - 7'd1;
		end else begin
			pre <= pre_top;
			post <= post - 8'd1;
		end

		if (start) begin
			txs <= next;
			tx_rp <= tx_rp + 4'd1;
			csn <= 1'b0;
			state <= RUN;
			// A frame that follows another with the select held: its first edge at once.
			edges <= state == TRAIL ? 5'd1 : 5'd0;
			active <= state == TRAIL;
		end else if (half) case (state)
			RUN: begin
				active <= !active;
				edges <= edges + 5'd1;
				if (sample)
					rxs <= {rxs[14:0], level};
				else if (edges != 5'd0)
					txs <= {txs[14:0], 1'b0};
				if (last) begin
					state <= TRAIL;
					edges <= 5'd0;
				end
			end
			TRAIL: begin
				csn <= 1'b1;
				state <= GAP;
			end
			default:
				state <= IDLE;
		endcase
	end
end

// ----------------------------------------------------------------------------
// Reads

wire       busy = state != IDLE || !tx_empty;
wire [3:0] ris = {tx_level <= 4'd4, rx_level >= 4'd4, 1'b0, ror};

always @ (*) begin
	hrdata = 32'h0;
	if (ren) case (reg_off)
		A_CR0:   hrdata = {16'h0, cr0};
		A_CR1:   hrdata = {28'h0, cr1};
		A_DR:    hrdata = rx_empty ? 32'h0 : {16'h0, rx_mem[rx_rp[2:0]]};
		A_SR:    hrdata = {27'h0, busy, rx_full, !rx_empty, !tx_full, tx_empty};
		A_CPSR:  hrdata = {24'h0, cpsr, 1'b0};
		A_IMSC:  hrdata = {28'h0, imsc};
		A_RIS:   hrdata = {28'h0, ris};
		A_MIS:   hrdata = {28'h0, ris & imsc};
		A_DMACR: hrdata = {30'h0, dmacr};
		default: hrdata = 32'h0;
	endcase
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
