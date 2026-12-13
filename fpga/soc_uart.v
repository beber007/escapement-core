// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// A UART for the SoC's console: 8 data bits, no parity, one stop bit, the bit time set
// in cycles. Software polls it; it raises no interrupt. The receiver keeps RX_DEPTH
// bytes, so that a line pasted at the console waits while the core is busy: the board's
// serial link has no flow control.
//
// AHB-Lite slave, zero wait states, word registers:
//   0x0 DATA    write: send the byte in 7:0, dropped if the transmitter is full;
//               read: the oldest byte received in 7:0 and taken, or bit 8 set if none
//   0x4 STATUS  bit 0 the transmitter full; bit 1 nothing received; bit 2 the
//               transmitter idle, all sent; bit 3 a byte lost, the receiver full
//               (write 1 to clear)
//   0x8 DIV     cycles a bit, less one: 108 at reset, 115,200 baud at 12.5 MHz

`default_nettype none

module soc_uart #(
	parameter DIV_RESET = 16'd108,
	parameter W_TX      = 4,       // 2^W_TX bytes to send
	parameter W_RX      = 8        // 2^W_RX bytes received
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

	output wire        tx,
	input  wire        rx
);

assign hready_resp = 1'b1;
assign hresp = 1'b0;

reg [15:0] div;

// ----------------------------------------------------------------------------
// The bus: the address phase registered, the access made in the data phase

reg       dp_valid;
reg       dp_write;
reg [3:2] dp_addr;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		dp_valid <= 1'b0;
		dp_write <= 1'b0;
		dp_addr <= 2'h0;
	end else if (hready) begin
		dp_valid <= hsel && htrans[1];
		dp_write <= hwrite;
		dp_addr <= haddr[3:2];
	end
end

wire wr_data   = dp_valid && dp_write && dp_addr == 2'h0;
wire wr_status = dp_valid && dp_write && dp_addr == 2'h1;
wire wr_div    = dp_valid && dp_write && dp_addr == 2'h2;
wire rd_data   = dp_valid && !dp_write && dp_addr == 2'h0;

// ----------------------------------------------------------------------------
// Transmitter

reg [7:0]    tx_mem [0:(1 << W_TX) - 1];
reg [W_TX:0] tx_wp, tx_rp;
wire         tx_empty = tx_wp == tx_rp;
wire         tx_full = tx_wp == {~tx_rp[W_TX], tx_rp[W_TX-1:0]};

reg [9:0]  tx_shift;     // stop, the byte, start: shifted out from bit 0
reg [3:0]  tx_bits;      // bits left to send
reg [15:0] tx_count;
assign tx = tx_bits == 4'd0 ? 1'b1 : tx_shift[0];

always @ (posedge clk) begin
	if (wr_data && !tx_full)
		tx_mem[tx_wp[W_TX-1:0]] <= hwdata[7:0];
end

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		tx_wp <= {W_TX+1{1'b0}};
		tx_rp <= {W_TX+1{1'b0}};
		tx_shift <= 10'h3ff;
		tx_bits <= 4'd0;
		tx_count <= 16'h0;
	end else begin
		if (wr_data && !tx_full)
			tx_wp <= tx_wp + 1'b1;
		if (tx_bits == 4'd0) begin
			if (!tx_empty) begin
				tx_shift <= {1'b1, tx_mem[tx_rp[W_TX-1:0]], 1'b0};
				tx_bits <= 4'd10;
				tx_count <= div;
				tx_rp <= tx_rp + 1'b1;
			end
		end else if (tx_count == 16'h0) begin
			tx_shift <= {1'b1, tx_shift[9:1]};
			tx_bits <= tx_bits - 4'd1;
			tx_count <= div;
		end else begin
			tx_count <= tx_count - 16'h1;
		end
	end
end

// ----------------------------------------------------------------------------
// Receiver: the line synchronised, a start bit's falling edge, then each bit sampled
// in its middle

reg [2:0] rx_sync;
wire      rx_in = rx_sync[2];

reg [7:0]    rx_mem [0:(1 << W_RX) - 1];
reg [W_RX:0] rx_wp, rx_rp;
wire         rx_empty = rx_wp == rx_rp;
wire         rx_full = rx_wp == {~rx_rp[W_RX], rx_rp[W_RX-1:0]};
reg          rx_lost;

reg        rx_busy;
reg [3:0]  rx_bits;      // bits sampled: start, 8 data, stop
reg [15:0] rx_count;
reg [7:0]  rx_byte;
reg        rx_push;

always @ (posedge clk) begin
	if (rx_push && !rx_full)
		rx_mem[rx_wp[W_RX-1:0]] <= rx_byte;
end

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		rx_sync <= 3'b111;
		rx_wp <= {W_RX+1{1'b0}};
		rx_rp <= {W_RX+1{1'b0}};
		rx_lost <= 1'b0;
		rx_busy <= 1'b0;
		rx_bits <= 4'd0;
		rx_count <= 16'h0;
		rx_byte <= 8'h0;
		rx_push <= 1'b0;
	end else begin
		rx_sync <= {rx_sync[1:0], rx};
		rx_push <= 1'b0;
		if (rx_push) begin
			if (rx_full)
				rx_lost <= 1'b1;
			else
				rx_wp <= rx_wp + 1'b1;
		end
		if (!rx_busy) begin
			if (!rx_in) begin
				rx_busy <= 1'b1;
				rx_bits <= 4'd0;
				rx_count <= {1'b0, div[15:1]};   // to the middle of the start bit
			end
		end else if (rx_count != 16'h0) begin
			rx_count <= rx_count - 16'h1;
		end else begin
			rx_count <= div;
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
		if (rd_data && !rx_empty)
			rx_rp <= rx_rp + 1'b1;
		if (wr_status && hwdata[3])
			rx_lost <= 1'b0;
	end
end

// ----------------------------------------------------------------------------
// Registers

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n)
		div <= DIV_RESET;
	else if (wr_div)
		div <= hwdata[15:0];
end

always @ (*) begin
	hrdata = 32'h0;
	if (dp_valid && !dp_write) case (dp_addr)
		2'h0: hrdata = rx_empty ? 32'h100 : {24'h0, rx_mem[rx_rp[W_RX-1:0]]};
		2'h1: hrdata = {28'h0, rx_lost, tx_empty && tx_bits == 4'd0, rx_empty, tx_full};
		2'h2: hrdata = {16'h0, div};
		default: hrdata = 32'h0;
	endcase
end

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
