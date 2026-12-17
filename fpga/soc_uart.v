// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// UART0 of the RP2350, an Arm PL011, as much of it as Escapement's driver
// (Escapement_UART.c) and a polled console use: 8 data bits, no parity, one stop bit,
// whatever LCR_H says; the baud rate from IBRD and FBRD, the clock divided by 16 times
// IBRD + FBRD / 64; FIFOs of 32 bytes, or of one with LCR_H.FEN clear; the receive,
// transmit, receive timeout and overrun interrupts on one line, the RP2350's UART0_IRQ.
// The receive FIFO keeps 256 bytes, not 32, so that a line pasted at the console waits
// while the core is busy: the board's serial link has no flow control. Its trigger
// levels are those of a FIFO of 32.
//
// It differs from the PL011 where software on the RP2350 does not look:
//   - It leaves reset as the console wants it, so that a program that does not set it
//     up, Escapement Forth among them, finds it working: enabled, FIFOs on, 115,200
//     baud at the SoC's clock (soc.v; IBRD 10, FBRD 11 at 18.75 MHz).
//   - IBRD and FBRD apply at once, not at the next write to LCR_H.
//   - A byte received without its stop bit is dropped, where the PL011 keeps it with
//     its framing error; DR reads its byte alone, no error bits. RSR keeps the overrun
//     bit, bit 3, cleared by any write to it.
//   - No modem lines, IrDA, DMA, break or loopback; those bits of CR are kept and do
//     nothing.
//
// AHB-Lite slave, zero wait states, word registers at their PL011 offsets: DR 0x000,
// RSR 0x004, FR 0x018, IBRD 0x024, FBRD 0x028, LCR_H 0x02c, CR 0x030, IFLS 0x034,
// IMSC 0x038, RIS 0x03c, MIS 0x040, ICR 0x044. Any other reads 0.

`default_nettype none

module soc_uart #(
	parameter IBRD_RESET = 16'd6,
	parameter FBRD_RESET = 6'd50,
	parameter W_RX       = 8       // 2^W_RX bytes received
) (
	input  wire        clk,
	input  wire        rst_n,

	input  wire        hsel,
	input  wire [31:0] haddr,
	input  wire        hwrite,
	input  wire [1:0]  htrans,
	input  wire        hready,
	input  wire [31:0] hwdata,
	output wire        hready_resp,
	output wire        hresp,
	output reg  [31:0] hrdata,

	output wire        irq,
	output wire        tx,
	input  wire        rx
);

localparam W_TX = 5;               // 32 bytes to send

assign hready_resp = 1'b1;
assign hresp = 1'b0;

// ----------------------------------------------------------------------------
// The bus: the address phase registered, the access made in the data phase

reg       dp_valid;
reg       dp_write;
reg [9:0] dp_addr;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		dp_valid <= 1'b0;
		dp_write <= 1'b0;
		dp_addr <= 10'h0;
	end else if (hready) begin
		dp_valid <= hsel && htrans[1];
		dp_write <= hwrite;
		dp_addr <= haddr[11:2];
	end
end

// HREADY too: a data phase stretched by another slave or master acts once, at its end.
wire wen = dp_valid && dp_write && hready;
wire ren = dp_valid && !dp_write && hready;

localparam A_DR    = 10'h000;
localparam A_RSR   = 10'h001;
localparam A_FR    = 10'h006;
localparam A_IBRD  = 10'h009;
localparam A_FBRD  = 10'h00a;
localparam A_LCR_H = 10'h00b;
localparam A_CR    = 10'h00c;
localparam A_IFLS  = 10'h00d;
localparam A_IMSC  = 10'h00e;
localparam A_RIS   = 10'h00f;
localparam A_MIS   = 10'h010;
localparam A_ICR   = 10'h011;

reg [15:0] ibrd;
reg [5:0]  fbrd;
reg [7:0]  lcr_h;
reg [15:0] cr;
reg [5:0]  ifls;
reg [10:0] imsc;

wire fen   = lcr_h[4];
wire tx_on = cr[0] && cr[8];
wire rx_on = cr[0] && cr[9];

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		ibrd <= IBRD_RESET;
		fbrd <= FBRD_RESET;
		lcr_h <= 8'h70;            // 8 bits, FIFOs on
		cr <= 16'h0301;            // enabled, transmitter and receiver on
		ifls <= 6'h12;             // both at half
		imsc <= 11'h0;
	end else if (wen) begin
		case (dp_addr)
			A_IBRD:  ibrd <= hwdata[15:0];
			A_FBRD:  fbrd <= hwdata[5:0];
			A_LCR_H: lcr_h <= hwdata[7:0];
			A_CR:    cr <= hwdata[15:0];
			A_IFLS:  ifls <= hwdata[5:0];
			A_IMSC:  imsc <= hwdata[10:0];
			default: ;
		endcase
	end
end

// ----------------------------------------------------------------------------
// The baud rate's 16 ticks a bit: an accumulator in 64ths of a cycle

wire [21:0] div64 = {ibrd, fbrd};
reg  [21:0] acc;
reg         tick;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		acc <= 22'h0;
		tick <= 1'b0;
	end else if (ibrd == 16'h0) begin
		acc <= 22'h0;              // no baud rate, as on the PL011
		tick <= 1'b0;
	end else if (acc < 22'd64) begin
		acc <= acc + div64 - 22'd64;
		tick <= 1'b1;
	end else begin
		acc <= acc - 22'd64;
		tick <= 1'b0;
	end
end

// ----------------------------------------------------------------------------
// Transmitter

reg  [7:0]    tx_mem [0:(1 << W_TX) - 1];
reg  [W_TX:0] tx_wp, tx_rp;
wire [W_TX:0] tx_level = tx_wp - tx_rp;
wire          tx_empty = tx_level == 0;
wire          tx_full = fen ? tx_level[W_TX] : !tx_empty;
wire          wr_dr = wen && dp_addr == A_DR;

reg [9:0] tx_shift;      // stop, the byte, start: shifted out from bit 0
reg [3:0] tx_bits;       // bits left to send
reg [3:0] tx_ticks;
assign tx = tx_bits == 4'd0 ? 1'b1 : tx_shift[0];

always @ (posedge clk) begin
	if (wr_dr && !tx_full)
		tx_mem[tx_wp[W_TX-1:0]] <= hwdata[7:0];
end

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		tx_wp <= {W_TX+1{1'b0}};
		tx_rp <= {W_TX+1{1'b0}};
		tx_shift <= 10'h3ff;
		tx_bits <= 4'd0;
		tx_ticks <= 4'd0;
	end else begin
		if (wr_dr && !tx_full)
			tx_wp <= tx_wp + 1'b1;
		// The next byte follows the last's stop bit with no gap.
		if (!tx_empty && tx_on && tick && (tx_bits == 4'd0 ||
				tx_bits == 4'd1 && tx_ticks == 4'd15)) begin
			tx_shift <= {1'b1, tx_mem[tx_rp[W_TX-1:0]], 1'b0};
			tx_bits <= 4'd10;
			tx_ticks <= 4'd0;
			tx_rp <= tx_rp + 1'b1;
		end else if (tx_bits != 4'd0 && tick) begin
			tx_ticks <= tx_ticks + 4'd1;
			if (tx_ticks == 4'd15) begin
				tx_shift <= {1'b1, tx_shift[9:1]};
				tx_bits <= tx_bits - 4'd1;
			end
		end
	end
end

// ----------------------------------------------------------------------------
// Receiver: the line synchronised, a start bit's falling edge, then each bit sampled
// in its middle, at the eighth of its 16 ticks

reg  [2:0] rx_sync;
wire       rx_in = rx_sync[2];

reg  [7:0]    rx_mem [0:(1 << W_RX) - 1];
reg  [W_RX:0] rx_wp, rx_rp;
wire [W_RX:0] rx_level = rx_wp - rx_rp;
wire          rx_empty = rx_level == 0;
wire          rx_full = fen ? rx_level[W_RX] : !rx_empty;
wire          rd_dr = ren && dp_addr == A_DR;

reg       rx_busy;
reg [3:0] rx_bits;       // bits sampled: start, 8 data, stop
reg [3:0] rx_ticks;
reg [7:0] rx_byte;
reg       rx_push;
reg       rx_over;       // a byte came on a full FIFO
reg [8:0] rx_idle;       // ticks since the last byte in or out, up to 32 bits' worth
reg       rsr_oe;

always @ (posedge clk) begin
	if (rx_push && !rx_full)
		rx_mem[rx_wp[W_RX-1:0]] <= rx_byte;
end

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		rx_sync <= 3'b111;
		rx_wp <= {W_RX+1{1'b0}};
		rx_rp <= {W_RX+1{1'b0}};
		rx_busy <= 1'b0;
		rx_bits <= 4'd0;
		rx_ticks <= 4'd0;
		rx_byte <= 8'h0;
		rx_push <= 1'b0;
		rx_over <= 1'b0;
		rx_idle <= 9'h0;
		rsr_oe <= 1'b0;
	end else begin
		rx_sync <= {rx_sync[1:0], rx};
		rx_push <= 1'b0;
		rx_over <= rx_push && rx_full;
		if (rx_push && !rx_full)
			rx_wp <= rx_wp + 1'b1;
		if (rx_push && rx_full)
			rsr_oe <= 1'b1;
		else if (wen && dp_addr == A_RSR)
			rsr_oe <= 1'b0;
		if (rx_push || rd_dr)
			rx_idle <= 9'h0;
		else if (tick && rx_idle != 9'h1ff)
			rx_idle <= rx_idle + 9'h1;
		if (!rx_busy) begin
			if (!rx_in && rx_on) begin
				rx_busy <= 1'b1;
				rx_bits <= 4'd0;
				rx_ticks <= 4'd0;
			end
		end else if (tick) begin
			rx_ticks <= rx_ticks + 4'd1;
			if (rx_ticks == 4'd7) begin
				rx_bits <= rx_bits + 4'd1;
				if (rx_bits == 4'd0) begin
					if (rx_in)
						rx_busy <= 1'b0;             // a glitch, not a start bit
				end else if (rx_bits <= 4'd8) begin
					rx_byte <= {rx_in, rx_byte[7:1]};
				end else begin
					rx_busy <= 1'b0;
					rx_push <= rx_in;                // a byte without its stop bit is dropped
				end
			end
		end
		if (rd_dr && !rx_empty)
			rx_rp <= rx_rp + 1'b1;
	end
end

// ----------------------------------------------------------------------------
// Interrupts: receive as the receive FIFO reaches its trigger level, transmit as the
// transmit FIFO falls to its own, each cleared by ICR or its FIFO back across; receive
// timeout as bytes have waited 32 bits with none coming or read, cleared by ICR or the
// FIFO emptied, and raised again 32 bits after a read that leaves some; overrun as a byte comes on a full FIFO, cleared by ICR. Without FIFOs the
// levels are a byte received and none to send.

function [5:0] trigger(input [2:0] sel);
	case (sel)
		3'd0:    trigger = 6'd4;
		3'd1:    trigger = 6'd8;
		3'd2:    trigger = 6'd16;
		3'd3:    trigger = 6'd24;
		default: trigger = 6'd28;
	endcase
endfunction

wire rx_at = fen ? rx_level >= trigger(ifls[5:3]) : !rx_empty;
wire tx_at = fen ? tx_level <= trigger(ifls[2:0]) : tx_empty;
wire rt_at = !rx_empty && rx_idle == 9'h1ff;

reg rx_at_r, tx_at_r, rt_at_r;
reg ris_rx, ris_tx, ris_rt, ris_oe;
wire [10:0] ris = {ris_oe, 3'b000, ris_rt, ris_tx, ris_rx, 4'h0};
wire [10:0] icr = wen && dp_addr == A_ICR ? hwdata[10:0] : 11'h0;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		rx_at_r <= 1'b0;
		tx_at_r <= 1'b1;
		rt_at_r <= 1'b0;
		ris_rx <= 1'b0;
		ris_tx <= 1'b0;
		ris_rt <= 1'b0;
		ris_oe <= 1'b0;
	end else begin
		rx_at_r <= rx_at;
		tx_at_r <= tx_at;
		rt_at_r <= rt_at;
		if (rx_at && !rx_at_r)
			ris_rx <= 1'b1;
		else if (icr[4] || !rx_at)
			ris_rx <= 1'b0;
		if (tx_at && !tx_at_r)
			ris_tx <= 1'b1;
		else if (icr[5] || !tx_at)
			ris_tx <= 1'b0;
		if (rt_at && !rt_at_r)
			ris_rt <= 1'b1;
		else if (icr[6] || rx_empty)
			ris_rt <= 1'b0;
		if (rx_over)
			ris_oe <= 1'b1;
		else if (icr[10])
			ris_oe <= 1'b0;
	end
end

assign irq = |(ris & imsc);

// ----------------------------------------------------------------------------
// Reads

wire busy = tx_bits != 4'd0 || !tx_empty;

always @ (*) begin
	hrdata = 32'h0;
	if (ren) case (dp_addr)
		A_DR:    hrdata = rx_empty ? 32'h0 : {24'h0, rx_mem[rx_rp[W_RX-1:0]]};
		A_RSR:   hrdata = {28'h0, rsr_oe, 3'b000};
		A_FR:    hrdata = {24'h0, tx_empty, rx_full, tx_full, rx_empty, busy, 3'b000};
		A_IBRD:  hrdata = {16'h0, ibrd};
		A_FBRD:  hrdata = {26'h0, fbrd};
		A_LCR_H: hrdata = {24'h0, lcr_h};
		A_CR:    hrdata = {16'h0, cr};
		A_IFLS:  hrdata = {26'h0, ifls};
		A_IMSC:  hrdata = {21'h0, imsc};
		A_RIS:   hrdata = {21'h0, ris};
		A_MIS:   hrdata = {21'h0, ris & imsc};
		default: hrdata = 32'h0;
	endcase
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
