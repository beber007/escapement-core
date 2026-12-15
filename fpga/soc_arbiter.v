// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The peripherals' bus, shared by the two cores: a slave of each core's data port, and
// the one master of the peripherals (the chip's registers, the UART, I2C, the watchdog
// and TIMER0), which take a transfer a cycle without waiting.
//
// A core's transfer goes out on the peripherals' bus in the cycle of its address phase,
// as if the core were alone, unless the other core's goes out then. It is then held
// here, goes out in the next cycle, and its core's data phase waits that cycle: HREADY
// low, from a register. A transfer held goes out before any new one, so that it waits
// that one cycle and no more; of two new ones in one cycle, core 0's goes first. A core
// whose transfer is held presents no new one, so one at most is held.
//
// hrdata_c is the peripherals' data in core c's data phase, 0 otherwise, so that the
// SoC ORs it with its other slaves'. The peripherals take an address phase whenever
// m_hready, the AND of their own, says so; they never wait, but it is passed on.

`default_nettype none

module soc_arbiter (
	input  wire        clk,
	input  wire        rst_n,
	input  wire        live1,          // core 1 out of reset

	input  wire        hsel0,
	input  wire [31:0] haddr0,
	input  wire        hwrite0,
	input  wire [1:0]  htrans0,
	input  wire        hready0,
	input  wire [31:0] hwdata0,
	output wire        hready_resp0,
	output wire        hresp0,
	output wire [31:0] hrdata0,

	input  wire        hsel1,
	input  wire [31:0] haddr1,
	input  wire        hwrite1,
	input  wire [1:0]  htrans1,
	input  wire        hready1,
	input  wire [31:0] hwdata1,
	output wire        hready_resp1,
	output wire        hresp1,
	output wire [31:0] hrdata1,

	output wire [31:0] m_haddr,
	output wire        m_hwrite,
	output wire [1:0]  m_htrans,
	output wire        m_hready,
	output wire [31:0] m_hwdata,
	input  wire        m_hready_resp,
	input  wire        m_hresp,
	input  wire [31:0] m_hrdata
);

wire new0 = hsel0 && htrans0[1] && hready0;
wire new1 = hsel1 && htrans1[1] && hready1;

// The transfer held, of core held_core. Core 1's is dropped if core 1 is reset first:
// its data would be the reset's zero.
reg        held_r;
reg        held_core;
reg [31:0] held_addr;
reg        held_write;
wire       held = held_r && (live1 || !held_core);

// Which goes out now: the one held, else a new one.
wire       go = held || new0 || new1;
wire       go_core = held ? held_core : !new0;
wire       go_held = held;
// The new transfer that does not go out now is held.
wire       hold0 = new0 && (held || go_core);
wire       hold1 = new1 && (held || !go_core);

assign m_htrans = go ? 2'b10 : 2'b00;
assign m_haddr  = go_held ? held_addr : go_core ? haddr1 : haddr0;
assign m_hwrite = go_held ? held_write : go_core ? hwrite1 : hwrite0;
assign m_hready = m_hready_resp;

// The peripherals' data phase: its core.
reg dvalid, dcore;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		held_r <= 1'b0;
		held_core <= 1'b0;
		held_addr <= 32'h0;
		held_write <= 1'b0;
		dvalid <= 1'b0;
		dcore <= 1'b0;
	end else if (m_hready) begin
		dvalid <= go;
		dcore <= go_core;
		held_r <= hold0 || hold1;
		if (hold0 || hold1) begin
			held_core <= hold1;
			held_addr <= hold1 ? haddr1 : haddr0;
			held_write <= hold1 ? hwrite1 : hwrite0;
		end
	end
end

assign m_hwdata = dcore ? hwdata1 : hwdata0;

// A core waits while its transfer is held, and while the peripherals' data phase of its
// own transfer waits.
assign hready_resp0 = !(held && !held_core) && !(dvalid && !dcore && !m_hready_resp);
assign hready_resp1 = !(held && held_core) && !(dvalid && dcore && !m_hready_resp);
assign hresp0 = dvalid && !dcore && m_hresp;
assign hresp1 = dvalid && dcore && m_hresp;
assign hrdata0 = dvalid && !dcore ? m_hrdata : 32'h0;
assign hrdata1 = dvalid && dcore ? m_hrdata : 32'h0;

endmodule

`ifndef YOSYS
`default_nettype wire
`endif
