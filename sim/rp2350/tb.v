// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// One Hazard3 core as on the RP2350, its two AHB5 ports, instruction and data, brought
// out to tb.cpp, which models the bus and the peripherals. As on the chip, each core has
// a port of each kind on the crossbar (RP2350 datasheet, 2.1). The debug module is left
// out: its inputs are tied off, as a core no debugger talks to sees them.

`default_nettype none

module tb (
	input  wire        clk,
	input  wire        rst_n,

	output wire [31:0] i_haddr,
	output wire        i_hwrite,
	output wire [1:0]  i_htrans,
	output wire [2:0]  i_hsize,
	input  wire        i_hready,
	input  wire        i_hresp,
	input  wire [31:0] i_hrdata,

	output wire [31:0] d_haddr,
	output wire        d_hwrite,
	output wire [1:0]  d_htrans,
	output wire [2:0]  d_hsize,
	output wire        d_hexcl,
	input  wire        d_hready,
	input  wire        d_hresp,
	input  wire        d_hexokay,
	output wire [31:0] d_hwdata,
	input  wire [31:0] d_hrdata,

	input  wire [51:0] irq,
	input  wire        soft_irq,
	input  wire        timer_irq
);

`include "config_rp2350.vh"

wire [NUM_IRQS-1:0] irq_core = irq;   // the RP2350's 52, the scheduler's above them

wire pwrup_req;
reg  pwrup_ack;
wire clk_en;
wire unblock_out;

always @ (posedge clk or negedge rst_n) begin
	if (!rst_n)
		pwrup_ack <= 1'b1;
	else
		pwrup_ack <= pwrup_req;
end

hazard3_cpu_2port #(
`include "hazard3_config_inst.vh"
) cpu (
	.clk                        (clk),
	.clk_always_on              (clk),
	.rst_n                      (rst_n),

	.pwrup_req                  (pwrup_req),
	.pwrup_ack                  (pwrup_ack),
	.clk_en                     (clk_en),
	.unblock_out                (unblock_out),
	.unblock_in                 (unblock_out),

	.i_haddr                    (i_haddr),
	.i_hwrite                   (i_hwrite),
	.i_htrans                   (i_htrans),
	.i_hsize                    (i_hsize),
	.i_hburst                   (),
	.i_hprot                    (),
	.i_hmastlock                (),
	.i_hmaster                  (),
	.i_hready                   (i_hready),
	.i_hresp                    (i_hresp),
	.i_hwdata                   (),
	.i_hrdata                   (i_hrdata),

	.d_haddr                    (d_haddr),
	.d_hexcl                    (d_hexcl),
	.d_hwrite                   (d_hwrite),
	.d_htrans                   (d_htrans),
	.d_hsize                    (d_hsize),
	.d_hburst                   (),
	.d_hprot                    (),
	.d_hmastlock                (),
	.d_hmaster                  (),
	.d_hready                   (d_hready),
	.d_hresp                    (d_hresp),
	.d_hexokay                  (d_hexokay),
	.d_hwdata                   (d_hwdata),
	.d_hrdata                   (d_hrdata),

	.dbg_req_halt               (1'b0),
	.dbg_req_halt_on_reset      (1'b0),
	.dbg_req_resume             (1'b0),
	.dbg_halted                 (),
	.dbg_running                (),
	.dbg_data0_rdata            (32'h0),
	.dbg_data0_wdata            (),
	.dbg_data0_wen              (),
	.dbg_instr_data             (32'h0),
	.dbg_instr_data_vld         (1'b0),
	.dbg_instr_data_rdy         (),
	.dbg_instr_caught_exception (),
	.dbg_instr_caught_ebreak    (),
	.dbg_sbus_addr              (32'h0),
	.dbg_sbus_write             (1'b0),
	.dbg_sbus_size              (2'h0),
	.dbg_sbus_vld               (1'b0),
	.dbg_sbus_rdy               (),
	.dbg_sbus_err               (),
	.dbg_sbus_wdata             (32'h0),
	.dbg_sbus_rdata             (),

	.irq                        (irq_core),
	.soft_irq                   (soft_irq),
	.timer_irq                  (timer_irq)
);

endmodule
