// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The SoC for a board: the core as sim/rp2350's tb configures it, its two ports on
// soc_sram at 0x20000000, a UART for a console at 0x40000000 on the data port, and
// Hazard3's debug module. OpenOCD loads an image and reads its results through the
// debug module (BOARD/BOARD.cfg). The interrupt inputs of the RP2350 are tied off:
// only Xh3edf's lines, inside the core, are used.
//
// DTM "ECP5" reaches the debug module through the ECP5's own JTAG port (Hazard3's
// hazard3_ecp5_jtag_dtm); "NONE" leaves it idle, for the simulation (soc_sim.cpp).

`default_nettype none

module soc #(
	parameter DTM = "ECP5"
) (
	input  wire clk,
	input  wire rst_n,
	output wire uart_tx,
	input  wire uart_rx
);

`include "config_rp2350.vh"

// ----------------------------------------------------------------------------
// Debug: the transport and the debug module, as in Hazard3's example_soc

wire        dmi_psel;
wire        dmi_penable;
wire        dmi_pwrite;
wire [8:0]  dmi_paddr;
wire [31:0] dmi_pwdata;
wire [31:0] dmi_prdata;
wire        dmi_pready;
wire        dmi_pslverr;
wire        dmihardreset_req;
wire        rst_n_dmi;

hazard3_reset_sync dmi_reset_sync (
	.clk       (clk),
	.rst_n_in  (rst_n && !dmihardreset_req),
	.rst_n_out (rst_n_dmi)
);

generate
if (DTM == "ECP5") begin: ecp5_dtm
	hazard3_ecp5_jtag_dtm dtm (
		.dmihardreset_req (dmihardreset_req),
		.clk_dmi          (clk),
		.rst_n_dmi        (rst_n_dmi),
		.dmi_psel         (dmi_psel),
		.dmi_penable      (dmi_penable),
		.dmi_pwrite       (dmi_pwrite),
		.dmi_paddr        (dmi_paddr),
		.dmi_pwdata       (dmi_pwdata),
		.dmi_prdata       (dmi_prdata),
		.dmi_pready       (dmi_pready),
		.dmi_pslverr      (dmi_pslverr)
	);
end else begin: no_dtm
	assign dmihardreset_req = 1'b0;
	assign dmi_psel = 1'b0;
	assign dmi_penable = 1'b0;
	assign dmi_pwrite = 1'b0;
	assign dmi_paddr = 9'h0;
	assign dmi_pwdata = 32'h0;
end
endgenerate

wire        sys_reset_req;
wire        hart_reset_req;
wire        hart_req_halt;
wire        hart_req_halt_on_reset;
wire        hart_req_resume;
wire        hart_halted;
wire        hart_running;
wire [31:0] hart_data0_rdata;
wire [31:0] hart_data0_wdata;
wire        hart_data0_wen;
wire [31:0] hart_instr_data;
wire        hart_instr_data_vld;
wire        hart_instr_data_rdy;
wire        hart_instr_caught_exception;
wire        hart_instr_caught_ebreak;
wire        rst_n_cpu;

hazard3_dm #(
	.N_HARTS      (1),
	.HAVE_SBA     (0),
	.NEXT_DM_ADDR (0)
) dm (
	.clk                         (clk),
	.rst_n                       (rst_n),
	.dmi_psel                    (dmi_psel),
	.dmi_penable                 (dmi_penable),
	.dmi_pwrite                  (dmi_pwrite),
	.dmi_paddr                   (dmi_paddr),
	.dmi_pwdata                  (dmi_pwdata),
	.dmi_prdata                  (dmi_prdata),
	.dmi_pready                  (dmi_pready),
	.dmi_pslverr                 (dmi_pslverr),
	.sys_reset_req               (sys_reset_req),
	.sys_reset_done              (rst_n_cpu),
	.hart_reset_req              (hart_reset_req),
	.hart_reset_done             (rst_n_cpu),
	.hart_req_halt               (hart_req_halt),
	.hart_req_halt_on_reset      (hart_req_halt_on_reset),
	.hart_req_resume             (hart_req_resume),
	.hart_halted                 (hart_halted),
	.hart_running                (hart_running),
	.hart_data0_rdata            (hart_data0_rdata),
	.hart_data0_wdata            (hart_data0_wdata),
	.hart_data0_wen              (hart_data0_wen),
	.hart_instr_data             (hart_instr_data),
	.hart_instr_data_vld         (hart_instr_data_vld),
	.hart_instr_data_rdy         (hart_instr_data_rdy),
	.hart_instr_caught_exception (hart_instr_caught_exception),
	.hart_instr_caught_ebreak    (hart_instr_caught_ebreak),
	.sbus_addr                   (),
	.sbus_write                  (),
	.sbus_size                   (),
	.sbus_vld                    (),
	.sbus_rdy                    (1'b0),
	.sbus_err                    (1'b0),
	.sbus_wdata                  (),
	.sbus_rdata                  (32'h0)
);

hazard3_reset_sync cpu_reset_sync (
	.clk       (clk),
	.rst_n_in  (rst_n && !sys_reset_req && !hart_reset_req),
	.rst_n_out (rst_n_cpu)
);

// ----------------------------------------------------------------------------
// The core and its SRAM

wire [31:0] i_haddr;
wire [1:0]  i_htrans;
wire        i_hready;
wire        i_hresp;
wire [31:0] i_hrdata;
wire [31:0] d_haddr;
wire        d_hwrite;
wire [1:0]  d_htrans;
wire [2:0]  d_hsize;
wire        d_hready;
wire        d_hresp;
wire [31:0] d_hwdata;
wire [31:0] d_hrdata;
wire        pwrup_req;
wire        unblock_out;

hazard3_cpu_2port #(
`include "hazard3_config_inst.vh"
) cpu (
	.clk                        (clk),
	.clk_always_on              (clk),
	.rst_n                      (rst_n_cpu),

	.pwrup_req                  (pwrup_req),
	.pwrup_ack                  (pwrup_req),
	.clk_en                     (),
	.unblock_out                (unblock_out),
	.unblock_in                 (unblock_out),

	.i_haddr                    (i_haddr),
	.i_hwrite                   (),
	.i_htrans                   (i_htrans),
	.i_hsize                    (),
	.i_hburst                   (),
	.i_hprot                    (),
	.i_hmastlock                (),
	.i_hmaster                  (),
	.i_hready                   (i_hready),
	.i_hresp                    (i_hresp),
	.i_hwdata                   (),
	.i_hrdata                   (i_hrdata),

	.d_haddr                    (d_haddr),
	.d_hexcl                    (),
	.d_hwrite                   (d_hwrite),
	.d_htrans                   (d_htrans),
	.d_hsize                    (d_hsize),
	.d_hburst                   (),
	.d_hprot                    (),
	.d_hmastlock                (),
	.d_hmaster                  (),
	.d_hready                   (d_hready),
	.d_hresp                    (d_hresp),
	.d_hexokay                  (1'b1),
	.d_hwdata                   (d_hwdata),
	.d_hrdata                   (d_hrdata),

	.dbg_req_halt               (hart_req_halt),
	.dbg_req_halt_on_reset      (hart_req_halt_on_reset),
	.dbg_req_resume             (hart_req_resume),
	.dbg_halted                 (hart_halted),
	.dbg_running                (hart_running),
	.dbg_data0_rdata            (hart_data0_rdata),
	.dbg_data0_wdata            (hart_data0_wdata),
	.dbg_data0_wen              (hart_data0_wen),
	.dbg_instr_data             (hart_instr_data),
	.dbg_instr_data_vld         (hart_instr_data_vld),
	.dbg_instr_data_rdy         (hart_instr_data_rdy),
	.dbg_instr_caught_exception (hart_instr_caught_exception),
	.dbg_instr_caught_ebreak    (hart_instr_caught_ebreak),
	.dbg_sbus_addr              (32'h0),
	.dbg_sbus_write             (1'b0),
	.dbg_sbus_size              (2'h0),
	.dbg_sbus_vld               (1'b0),
	.dbg_sbus_rdy               (),
	.dbg_sbus_err               (),
	.dbg_sbus_wdata             (32'h0),
	.dbg_sbus_rdata             (),

	.irq                        ({NUM_IRQS{1'b0}}),
	.soft_irq                   (1'b0),
	.timer_irq                  (1'b0)
);

// The data port's slaves, by the address's top nibble: 0x2 the SRAM, 0x4 the UART.
// Both answer without waiting, so the data phase's slave is the one of the address
// phase before; an address of neither reads 0.
wire       d_sel_sram = d_haddr[31:28] == 4'h2;
wire       d_sel_uart = d_haddr[31:28] == 4'h4;
reg  [1:0] d_dphase;   // the slave of the data phase: bit 0 the SRAM, bit 1 the UART
always @ (posedge clk or negedge rst_n_cpu)
	if (!rst_n_cpu)
		d_dphase <= 2'b00;
	else if (d_hready)
		d_dphase <= d_htrans[1] ? {d_sel_uart, d_sel_sram} : 2'b00;

wire [31:0] sram_hrdata;
wire [31:0] uart_hrdata;
wire        sram_hready;
wire        sram_hresp;
wire        uart_hready;
wire        uart_hresp;
assign d_hready = sram_hready && uart_hready;
assign d_hresp = d_dphase[0] ? sram_hresp : d_dphase[1] ? uart_hresp : 1'b0;
assign d_hrdata = d_dphase[0] ? sram_hrdata : d_dphase[1] ? uart_hrdata : 32'h0;

soc_uart uart (
	.clk         (clk),
	.rst_n       (rst_n_cpu),
	.hsel        (d_sel_uart),
	.haddr       (d_haddr),
	.hwrite      (d_hwrite),
	.htrans      (d_htrans),
	.hready      (d_hready),
	.hwdata      (d_hwdata),
	.hready_resp (uart_hready),
	.hresp       (uart_hresp),
	.hrdata      (uart_hrdata),
	.tx          (uart_tx),
	.rx          (uart_rx)
);

soc_sram sram (
	.clk      (clk),
	.rst_n    (rst_n_cpu),
	.i_haddr  (i_haddr),
	.i_htrans (i_htrans),
	.i_hready (i_hready),
	.i_hresp  (i_hresp),
	.i_hrdata (i_hrdata),
	.d_haddr  (d_haddr),
	.d_hwrite (d_hwrite),
	.d_htrans (d_sel_sram ? d_htrans : 2'b00),
	.d_hsize  (d_hsize),
	.d_hready (sram_hready),
	.d_hresp  (sram_hresp),
	.d_hwdata (d_hwdata),
	.d_hrdata (sram_hrdata)
);

endmodule
