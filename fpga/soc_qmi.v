// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The board's SPI flash, as the RP2350's QMI shows its own: read through a window of the
// memory map, the XIP, and driven by software through QMI's direct mode, at its address,
// so that code which erases and programs a Pico 2's flash through those registers runs
// here as it is.
//
//   0x400d0000 QMI, its direct mode only
//     0x00 DIRECT_CSR  31:30 RXDELAY, kept, unused; 29:22 CLKDIV, kept, unused: SCK is
//                      always the SoC's clock halved; 20:18 RXLEVEL, 17 RXFULL, 16
//                      RXEMPTY, 14:12 TXLEVEL, 11 TXEMPTY, 10 TXFULL, read only; 7
//                      AUTO_CS1N, 3 ASSERT_CS1N, kept, no chip select 1; 6 AUTO_CS0N;
//                      2 ASSERT_CS0N; 1 BUSY, read only; 0 EN
//     0x04 DIRECT_TX   write: 20 NOPUSH, 18 DWIDTH (16 bits if set, 8 if clear), 15:0
//                      DATA; 19 OE and 17:16 IWIDTH ignored, single width only
//     0x08 DIRECT_RX   read: 15:0, the oldest entry, popped
//   0x10000000 to 0x10ffffff, the XIP: the flash's 16 MiB, read only
//
// The FIFOs hold 4 entries each, as the RP2350's. While EN is set, each entry of
// DIRECT_TX is shifted out, each byte MSB first, the low byte first when 16 bits, and as many bits
// are shifted in and pushed into DIRECT_RX, their first byte low, unless NOPUSH; the
// shifting waits while DIRECT_RX is full. BUSY is set while bits are shifted, or would
// be but for a full DIRECT_RX, or while a read of the XIP is under way. CS is asserted
// while ASSERT_CS0N is set, EN or not, and while BUSY is with AUTO_CS0N, and by the XIP's
// own reads. A write to DIRECT_TX while it is full is lost; a read of an empty DIRECT_RX
// gives 0. The atomic aliases (0x1000 XOR, 0x2000 SET, 0x3000 CLR) act on DIRECT_CSR;
// QMI's other registers, its windows' timings and formats and ATRANS, read 0 and take no
// write: the XIP's read is fixed.
//
// A read of the XIP is a command 0x03 with a 24-bit address, single width, 32 bits in:
// 64 SCK, some 132 cycles a word. Any size reads the whole word; the core takes its
// bytes. A write there, or a read while EN is set, gets AHB's ERROR, as the RP2350's
// QMI gives one to a memory-mapped access in direct mode. A read waits for bits being
// shifted in direct mode to end. SCK is mode 0: MOSI changes as SCK falls, and MISO,
// which the flash drives after that fall, is sampled as SCK rises, half a period later.
// After reset, eight SCK pulses with CS high, which the flash ignores, come before any
// transfer: the ECP5's USRMCLK may drop its first edges after configuration.
//
// Two AHB-Lite slaves: the registers on the peripherals' bus, zero wait states; the XIP
// on the memory bus, which waits for its read.

`default_nettype none

module soc_qmi (
	input  wire        clk,
	input  wire        rst_n,

	// The registers, 0x400d0000 to 0x400d3fff.
	input  wire        hsel,
	input  wire [31:0] haddr,
	input  wire        hwrite,
	input  wire [1:0]  htrans,
	input  wire        hready,
	input  wire [31:0] hwdata,
	output wire        hready_resp,
	output wire        hresp,
	output reg  [31:0] hrdata,

	// The XIP, 0x10000000 to 0x10ffffff.
	input  wire        x_hsel,
	input  wire [31:0] x_haddr,
	input  wire        x_hwrite,
	input  wire [1:0]  x_htrans,
	input  wire        x_hready,
	output wire        x_hready_resp,
	output wire        x_hresp,
	output wire [31:0] x_hrdata,

	output reg         csn,
	output reg         sck,
	output reg         mosi,
	input  wire        miso
);

assign hready_resp = 1'b1;
assign hresp = 1'b0;

// ----------------------------------------------------------------------------
// The registers' data phase.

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
wire is_csr = reg_off == 12'h000;
wire is_tx  = reg_off == 12'h004 && alias == 2'd0;
wire is_rx  = reg_off == 12'h008 && alias == 2'd0;
wire wen = dp_valid && dp_write && hready;
wire ren = dp_valid && !dp_write && hready;

function [31:0] aliased(input [31:0] old, input [31:0] value, input [1:0] how);
	case (how)
		2'd1:    aliased = old ^ value;
		2'd2:    aliased = old | value;
		2'd3:    aliased = old & ~value;
		default: aliased = value;
	endcase
endfunction

// ----------------------------------------------------------------------------
// DIRECT_CSR's fields kept, and the FIFOs.

reg       en, assert_cs0, assert_cs1, auto_cs0, auto_cs1;
reg [7:0] clkdiv;
reg [1:0] rxdelay;

reg [17:0] tx_fifo [0:3];   // {NOPUSH, DWIDTH, DATA}
reg [1:0]  tx_rd, tx_wr;
reg [2:0]  tx_count;
reg [15:0] rx_fifo [0:3];
reg [1:0]  rx_rd, rx_wr;
reg [2:0]  rx_count;

wire tx_empty = tx_count == 3'd0;
wire tx_full  = tx_count == 3'd4;
wire rx_empty = rx_count == 3'd0;
wire rx_full  = rx_count == 3'd4;

// ----------------------------------------------------------------------------
// The shifter, shared by direct mode and the XIP. A transfer is bits bits, each two
// cycles: SCK low with MOSI set, then SCK high, MISO sampled as it ends.

reg        active;     // bits are being shifted
reg        xip;        // by the XIP's read
reg        push;       // the entry's bits go into DIRECT_RX at its end
reg        wide;       // the entry is 16 bits
reg [6:0]  bits;       // left to shift
reg        high;       // SCK's high half
reg [31:0] sh_out, sh_in;
reg        gap;        // a cycle of CS high after the XIP's read
reg        warm;       // the pulses after reset, CS high

// The XIP's data phase: waiting for the shifter, or for its error's second cycle.
reg        x_pend, x_err1, x_err2, x_done;
reg [23:0] x_addr;
reg [31:0] x_word;

wire x_start     = !active && !gap && !warm && x_pend && !en;
wire x_start_err = !active && !warm && x_pend && en;
wire start_entry = !active && !gap && !warm && en && !tx_empty && !x_start_err &&
                   (tx_fifo[tx_rd][17] || !rx_full);

wire busy = active || en && !tx_empty;

wire [31:0] csr = {rxdelay, clkdiv, 1'b0, rx_count, rx_full, rx_empty, 1'b0, tx_count,
                   tx_empty, tx_full, 2'b00, auto_cs1, auto_cs0, 2'b00, assert_cs1,
                   assert_cs0, busy, en};
wire [31:0] csr_new = aliased(csr, hwdata, alias);

// A pop in this cycle: of DIRECT_TX by the shifter, of DIRECT_RX by a read.
wire tx_pop  = start_entry;
wire tx_push = wen && is_tx && !tx_full;
wire rx_pop  = ren && is_rx && !rx_empty;
wire rx_push = active && !xip && push && high && bits == 7'd1;

wire [15:0] rx_value = wide ? {sh_in[7:0], sh_in[15:8]} : {8'h00, sh_in[7:0]};

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		en <= 1'b0;
		assert_cs0 <= 1'b0;
		assert_cs1 <= 1'b0;
		auto_cs0 <= 1'b0;
		auto_cs1 <= 1'b0;
		clkdiv <= 8'h06;
		rxdelay <= 2'h0;
		tx_rd <= 2'd0;
		tx_wr <= 2'd0;
		tx_count <= 3'd0;
		rx_rd <= 2'd0;
		rx_wr <= 2'd0;
		rx_count <= 3'd0;
	end else begin
		if (wen && is_csr) begin
			en <= csr_new[0];
			assert_cs0 <= csr_new[2];
			assert_cs1 <= csr_new[3];
			auto_cs0 <= csr_new[6];
			auto_cs1 <= csr_new[7];
			clkdiv <= csr_new[29:22];
			rxdelay <= csr_new[31:30];
		end
		if (tx_push)
			tx_wr <= tx_wr + 2'd1;
		if (tx_pop)
			tx_rd <= tx_rd + 2'd1;
		tx_count <= tx_count + {2'b00, tx_push} - {2'b00, tx_pop};
		if (rx_push)
			rx_wr <= rx_wr + 2'd1;
		if (rx_pop)
			rx_rd <= rx_rd + 2'd1;
		rx_count <= rx_count + {2'b00, rx_push} - {2'b00, rx_pop};
	end
end

always @ (posedge clk) begin
	if (tx_push)
		tx_fifo[tx_wr] <= {hwdata[20], hwdata[18], hwdata[15:0]};
	if (rx_push)
		rx_fifo[rx_wr] <= rx_value;
end

// ----------------------------------------------------------------------------
// The XIP's slave.

wire x_take = x_hsel && x_htrans[1] && x_hready;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		x_pend <= 1'b0;
		x_err1 <= 1'b0;
		x_err2 <= 1'b0;
		x_done <= 1'b0;
		x_addr <= 24'h0;
	end else begin
		x_err2 <= x_err1;
		x_err1 <= x_take && x_hwrite || x_start_err;
		x_done <= 1'b0;
		if (x_take && !x_hwrite) begin
			x_pend <= 1'b1;
			x_addr <= {x_haddr[23:2], 2'b00};
		end else if (x_start || x_start_err) begin
			x_pend <= 1'b0;
		end
		if (active && xip && high && bits == 7'd1)
			x_done <= 1'b1;
	end
end

wire x_waiting = x_pend || active && xip;
assign x_hready_resp = !(x_waiting || x_err1);
assign x_hresp = x_err1 || x_err2;
// The flash's first byte, at the lowest address, is the word's low byte.
assign x_hrdata = x_done ? {x_word[7:0], x_word[15:8], x_word[23:16], x_word[31:24]} :
                  32'h0;

// ----------------------------------------------------------------------------
// The shifter and the pins.

// What BUSY and the XIP's CS will be after this edge, so that CS falls with the first
// SCK low half and rises once the last bit's high half has ended.
wire last_bit    = active && high && bits == 7'd1;
wire xip_cs_next = x_start || active && xip && !last_bit;
wire busy_next   = start_entry || active && !last_bit || en && tx_count > {2'b00, tx_pop};

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		active <= 1'b0;
		xip <= 1'b0;
		push <= 1'b0;
		wide <= 1'b0;
		bits <= 7'd0;
		high <= 1'b0;
		sh_out <= 32'h0;
		sh_in <= 32'h0;
		gap <= 1'b0;
		warm <= 1'b1;
		x_word <= 32'h0;
		sck <= 1'b0;
		mosi <= 1'b0;
		csn <= 1'b1;
	end else begin
		gap <= 1'b0;
		if (warm && !active) begin
			active <= 1'b1;
			xip <= 1'b0;
			push <= 1'b0;
			bits <= 7'd8;
			high <= 1'b0;
			sh_out <= 32'h0;
		end else if (start_entry) begin
			active <= 1'b1;
			xip <= 1'b0;
			push <= !tx_fifo[tx_rd][17];
			wide <= tx_fifo[tx_rd][16];
			bits <= tx_fifo[tx_rd][16] ? 7'd16 : 7'd8;
			high <= 1'b0;
			sh_out <= tx_fifo[tx_rd][16] ? {tx_fifo[tx_rd][7:0], tx_fifo[tx_rd][15:8], 16'h0} :
			                               {tx_fifo[tx_rd][7:0], 24'h0};
			sck <= 1'b0;
			mosi <= tx_fifo[tx_rd][7];
		end else if (x_start) begin
			active <= 1'b1;
			xip <= 1'b1;
			push <= 1'b0;
			bits <= 7'd64;
			high <= 1'b0;
			sh_out <= {8'h03, x_addr};
			sck <= 1'b0;
			mosi <= 1'b0;   // 0x03's first bit
		end else if (active) begin
			if (!high) begin
				sck <= 1'b1;
				high <= 1'b1;
				sh_in <= {sh_in[30:0], miso};
			end else begin
				sck <= 1'b0;
				high <= 1'b0;
				sh_out <= {sh_out[30:0], 1'b0};
				mosi <= sh_out[30];
				bits <= bits - 7'd1;
				if (bits == 7'd1) begin
					active <= 1'b0;
					warm <= 1'b0;
					mosi <= 1'b0;
					if (xip) begin
						x_word <= sh_in;
						gap <= 1'b1;
					end
				end
			end
		end
		// CS: as software asks it, and the XIP's for its read; high in the gap after the
		// XIP's read, even if ASSERT_CS0N is set, so that the flash ends that read.
		csn <= warm || last_bit && xip || !(assert_cs0 || auto_cs0 && busy_next || xip_cs_next);
	end
end


always @ (*) begin
	hrdata = 32'h0;
	if (dp_valid && !dp_write) begin
		if (is_csr)
			hrdata = csr;
		else if (is_rx)
			hrdata = rx_empty ? 32'h0 : {16'h0, rx_fifo[rx_rd]};
	end
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
