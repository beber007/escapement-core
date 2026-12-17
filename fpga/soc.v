// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The SoC for a board: two cores, each as sim/rp2350's tb configures it, their four
// ports on soc_sram at 0x20000000, Hazard3's debug module for both, and on the data
// ports, at the RP2350's addresses so that Escapement Forth's I2C examples run
// unchanged, two I2C controllers (soc_i2c) and the registers of the chip they need
// (soc_chip), with a UART for a console, at the RP2350's UART0 but not its PL011
// (soc_uart), and the RP2350's watchdog (soc_watchdog). For Escapement's port to the
// RP2350, its TIMER0 (soc_timer), the registers its clocks' setup waits on and its
// PSM's FRCE_OFF (soc_chip), and its SIO (soc_sio). For a program's inputs and
// outputs, IO_BANK0 with the pins' interrupts (soc_io), the PWM (soc_pwm) and SPI0
// (soc_spi). OpenOCD loads an image and reads its results through the debug module
// (BOARD/BOARD.cfg).
//
// Core 0 starts at 0x20000000. Core 1 starts in its ROM at 0x00000000 (soc_rom), and
// waits there for core 0 to launch it through SIO's FIFOs, as on the RP2350; FRCE_OFF's
// PROC1 holds it in reset. TIMER0's alarms drive core 0's IRQs 0 to 3, as on the RP2350,
// the PWM's wraps its IRQ 8, the pins' events its IRQ 21, UART0 its IRQ 33, and SIO's
// RISCV_SOFTIRQ each core's soft_irq; the other interrupt
// inputs are tied off, and the timer_irq too: the RP2350's RISC-V timer is not here.
// Each core's h3.unblock wakes both.
//
// The peripherals are shared through soc_arbiter, which makes a core wait a cycle when
// both reach them at once; the SRAM makes one wait a cycle when both write one of its
// stripes at once; SIO has a port for each. soc_monitor is the SRAM's global exclusive
// monitor, for lr.w, sc.w and the AMOs between the cores.
//
// DTM "ECP5" reaches the debug module through the ECP5's own JTAG port (Hazard3's
// hazard3_ecp5_jtag_dtm); "NONE" leaves it idle, for the simulation (soc_sim.cpp).

`default_nettype none

module soc #(
	parameter DTM = "ECP5",
	// The GPIO the board has, a bit each, which keep a function and have interrupts in
	// IO_BANK0, and the PWM's slices built, those of the pins it brings out: on the
	// ULX3S GPIO 2, 3, 4, 10 to 15 and 25 (top.v), and slices 1, 2 and 4.
	parameter PINS = 32'h0200fc1c,
	parameter PWM_SLICES = 8'b00010110
) (
	input  wire clk,
	input  wire rst_n,
	output wire uart_tx,
	input  wire uart_rx,
	// GPIO 0 to 31: what the SoC drives, SIO's GPIO_OUT where GPIO_OE is set, or the
	// pin's PWM channel where IO_BANK0's FUNCSEL gives it to PWM; pins, the levels the
	// board brings in, which SIO's GPIO_IN and IO_BANK0's interrupts read ORed with gpio
	output wire [31:0] gpio,
	input  wire [31:0] pins,
	// SPI0: the clock, the data out, the select, low for a frame, and the data in
	output wire spi_sck,
	output wire spi_tx,
	output wire spi_csn,
	input  wire spi_rx,
	// I2C0 and I2C1, open drain: _low pulls the line low, _in reads it
	output wire [1:0] i2c_scl_low,
	output wire [1:0] i2c_sda_low,
	input  wire [1:0] i2c_scl_in,
	input  wire [1:0] i2c_sda_in,
	// The SPI flash (soc_qmi); the board sends SCK through its USRMCLK
	output wire flash_csn,
	output wire flash_sck,
	output wire flash_mosi,
	input  wire flash_miso,
	// The SDRAM (soc_sdram); the board gives it the clock inverted, and buffers DQ
	output wire        sdram_cke,
	output wire        sdram_csn,
	output wire        sdram_rasn,
	output wire        sdram_casn,
	output wire        sdram_wen,
	output wire [1:0]  sdram_ba,
	output wire [12:0] sdram_a,
	output wire [1:0]  sdram_dqm,
	output wire [15:0] sdram_dq_o,
	output wire        sdram_dq_oe,
	input  wire [15:0] sdram_dq_i
);

`include "config_rp2350.vh"

// The SoC's clock, in kHz, from fpga/clock.mk: TIMER0's and the watchdog's microsecond,
// the UART's divisor at reset, 115,200 baud, and the I2C's weight of a cycle in the
// RP2350's 150 MHz, and the PWM's.
`ifndef SOC_KHZ
`define SOC_KHZ 18750
`endif
localparam SOC_KHZ    = `SOC_KHZ;
localparam UART_DIV64 = (SOC_KHZ * 4000 + 57600) / 115200;   // IBRD and FBRD, in 64ths
localparam I2C_WEIGHT = 150000 / SOC_KHZ;
localparam PWM_WEIGHT = 150000 / SOC_KHZ;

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
wire [1:0]  hart_reset_req;
wire [1:0]  hart_req_halt;
wire [1:0]  hart_req_halt_on_reset;
wire [1:0]  hart_req_resume;
wire [1:0]  hart_halted;
wire [1:0]  hart_running;
wire [63:0] hart_data0_rdata;
wire [63:0] hart_data0_wdata;
wire [1:0]  hart_data0_wen;
wire [63:0] hart_instr_data;
wire [1:0]  hart_instr_data_vld;
wire [1:0]  hart_instr_data_rdy;
wire [1:0]  hart_instr_caught_exception;
wire [1:0]  hart_instr_caught_ebreak;
wire        rst_n_cpu;     // core 0 and the peripherals
wire        rst_n_cpu0;
wire        rst_n_cpu1;

hazard3_dm #(
	.N_HARTS      (2),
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
	.hart_reset_done             ({rst_n_cpu1, rst_n_cpu0}),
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

// The watchdog resets the cores and the peripherals, as the RP2350's resets all but its
// oscillators once software sets PSM_WDSEL, but not itself nor the debug module. The
// debugger's resets of the system and of core 0 reset it too: an image it loads finds
// it as at power on. Its reset of core 1 resets core 1 alone, as FRCE_OFF's PROC1 does.
wire wd_reset_req;
wire rst_n_wd;
wire proc1_off;

hazard3_reset_sync wd_reset_sync (
	.clk       (clk),
	.rst_n_in  (rst_n && !sys_reset_req && !hart_reset_req[0]),
	.rst_n_out (rst_n_wd)
);

hazard3_reset_sync cpu_reset_sync (
	.clk       (clk),
	.rst_n_in  (rst_n && !sys_reset_req && !hart_reset_req[0] && !wd_reset_req),
	.rst_n_out (rst_n_cpu)
);

assign rst_n_cpu0 = rst_n_cpu;

// Core 1 is reset a cycle after it is asked to be, by the PSM or the debugger, and
// starts no transfer in that cycle: a write in its data phase then completes with its
// data, where the reset would have zeroed it. Asked for one cycle, it is still reset.
wire core1_stop = proc1_off || hart_reset_req[1];
reg  core1_stop_r;
always @ (posedge clk or negedge rst_n_cpu)
	if (!rst_n_cpu)
		core1_stop_r <= 1'b1;
	else
		core1_stop_r <= core1_stop;

hazard3_reset_sync cpu1_reset_sync (
	.clk       (clk),
	.rst_n_in  (rst_n_cpu && !core1_stop_r),
	.rst_n_out (rst_n_cpu1)
);

// ----------------------------------------------------------------------------
// The cores

wire [31:0] i0_haddr, i1_haddr;
wire [1:0]  i0_htrans, i1_htrans;
wire [31:0] i0_hrdata, i1_hrdata;
wire [31:0] d0_haddr, d1_haddr;
wire        d0_hwrite, d1_hwrite;
wire [1:0]  d0_htrans, d1_htrans;
wire [2:0]  d0_hsize, d1_hsize;
wire        d0_hready, d1_hready;
wire        d0_hresp, d1_hresp;
wire [31:0] d0_hwdata, d1_hwdata;
wire [31:0] d0_hrdata, d1_hrdata;
wire        d0_hexcl, d1_hexcl, d0_hexokay, d1_hexokay;
wire        pwrup_req0, pwrup_req1;
wire [1:0]  unblock_out;

wire [3:0] timer_irq;
wire       uart_irq;   // UART0_IRQ, line 33, to core 0 only
wire       pwm_irq;    // PWM_IRQ_WRAP_0, line 8
wire       io_irq;     // IO_IRQ_BANK0, line 21
wire [1:0] sio_soft_irq;

hazard3_cpu_2port #(
`include "soc_config_inst.vh"
) cpu0 (
	.clk                        (clk),
	.clk_always_on              (clk),
	.rst_n                      (rst_n_cpu0),

	.pwrup_req                  (pwrup_req0),
	.pwrup_ack                  (pwrup_req0),
	.clk_en                     (),
	.unblock_out                (unblock_out[0]),
	.unblock_in                 (|unblock_out),

	.i_haddr                    (i0_haddr),
	.i_hwrite                   (),
	.i_htrans                   (i0_htrans),
	.i_hsize                    (),
	.i_hburst                   (),
	.i_hprot                    (),
	.i_hmastlock                (),
	.i_hmaster                  (),
	.i_hready                   (1'b1),
	.i_hresp                    (1'b0),
	.i_hwdata                   (),
	.i_hrdata                   (i0_hrdata),

	.d_haddr                    (d0_haddr),
	.d_hexcl                    (d0_hexcl),
	.d_hwrite                   (d0_hwrite),
	.d_htrans                   (d0_htrans),
	.d_hsize                    (d0_hsize),
	.d_hburst                   (),
	.d_hprot                    (),
	.d_hmastlock                (),
	.d_hmaster                  (),
	.d_hready                   (d0_hready),
	.d_hresp                    (d0_hresp),
	.d_hexokay                  (d0_hexokay),
	.d_hwdata                   (d0_hwdata),
	.d_hrdata                   (d0_hrdata),

	.dbg_req_halt               (hart_req_halt[0]),
	.dbg_req_halt_on_reset      (hart_req_halt_on_reset[0]),
	.dbg_req_resume             (hart_req_resume[0]),
	.dbg_halted                 (hart_halted[0]),
	.dbg_running                (hart_running[0]),
	.dbg_data0_rdata            (hart_data0_rdata[32 * 0 +: 32]),
	.dbg_data0_wdata            (hart_data0_wdata[32 * 0 +: 32]),
	.dbg_data0_wen              (hart_data0_wen[0]),
	.dbg_instr_data             (hart_instr_data[32 * 0 +: 32]),
	.dbg_instr_data_vld         (hart_instr_data_vld[0]),
	.dbg_instr_data_rdy         (hart_instr_data_rdy[0]),
	.dbg_instr_caught_exception (hart_instr_caught_exception[0]),
	.dbg_instr_caught_ebreak    (hart_instr_caught_ebreak[0]),
	.dbg_sbus_addr              (32'h0),
	.dbg_sbus_write             (1'b0),
	.dbg_sbus_size              (2'h0),
	.dbg_sbus_vld               (1'b0),
	.dbg_sbus_rdy               (),
	.dbg_sbus_err               (),
	.dbg_sbus_wdata             (32'h0),
	.dbg_sbus_rdata             (),

	.irq                        ({{NUM_IRQS-34{1'b0}}, uart_irq, 11'h0, io_irq, 12'h0, pwm_irq,
	                             4'h0, timer_irq}),
	.soft_irq                   (sio_soft_irq[0]),
	.timer_irq                  (1'b0)
);

// Core 1: the same but for its hart id. Its interrupts: SIO's soft one only.
hazard3_cpu_2port #(
`define HAZARD3_CONFIG_INST_NO_MHARTID
`include "soc_config_inst.vh"
,
.MHARTID_VAL         (32'h1)
) cpu1 (
	.clk                        (clk),
	.clk_always_on              (clk),
	.rst_n                      (rst_n_cpu1),

	.pwrup_req                  (pwrup_req1),
	.pwrup_ack                  (pwrup_req1),
	.clk_en                     (),
	.unblock_out                (unblock_out[1]),
	.unblock_in                 (|unblock_out),

	.i_haddr                    (i1_haddr),
	.i_hwrite                   (),
	.i_htrans                   (i1_htrans),
	.i_hsize                    (),
	.i_hburst                   (),
	.i_hprot                    (),
	.i_hmastlock                (),
	.i_hmaster                  (),
	.i_hready                   (1'b1),
	.i_hresp                    (1'b0),
	.i_hwdata                   (),
	.i_hrdata                   (i1_hrdata),

	.d_haddr                    (d1_haddr),
	.d_hexcl                    (d1_hexcl),
	.d_hwrite                   (d1_hwrite),
	.d_htrans                   (d1_htrans),
	.d_hsize                    (d1_hsize),
	.d_hburst                   (),
	.d_hprot                    (),
	.d_hmastlock                (),
	.d_hmaster                  (),
	.d_hready                   (d1_hready),
	.d_hresp                    (d1_hresp),
	.d_hexokay                  (d1_hexokay),
	.d_hwdata                   (d1_hwdata),
	.d_hrdata                   (d1_hrdata),

	.dbg_req_halt               (hart_req_halt[1]),
	.dbg_req_halt_on_reset      (hart_req_halt_on_reset[1]),
	.dbg_req_resume             (hart_req_resume[1]),
	.dbg_halted                 (hart_halted[1]),
	.dbg_running                (hart_running[1]),
	.dbg_data0_rdata            (hart_data0_rdata[32 * 1 +: 32]),
	.dbg_data0_wdata            (hart_data0_wdata[32 * 1 +: 32]),
	.dbg_data0_wen              (hart_data0_wen[1]),
	.dbg_instr_data             (hart_instr_data[32 * 1 +: 32]),
	.dbg_instr_data_vld         (hart_instr_data_vld[1]),
	.dbg_instr_data_rdy         (hart_instr_data_rdy[1]),
	.dbg_instr_caught_exception (hart_instr_caught_exception[1]),
	.dbg_instr_caught_ebreak    (hart_instr_caught_ebreak[1]),
	.dbg_sbus_addr              (32'h0),
	.dbg_sbus_write             (1'b0),
	.dbg_sbus_size              (2'h0),
	.dbg_sbus_vld               (1'b0),
	.dbg_sbus_rdy               (),
	.dbg_sbus_err               (),
	.dbg_sbus_wdata             (32'h0),
	.dbg_sbus_rdata             (),

	.irq                        ({NUM_IRQS{1'b0}}),
	.soft_irq                   (sio_soft_irq[1]),
	.timer_irq                  (1'b0)
);

// ----------------------------------------------------------------------------
// The buses
//
// Core 0's instruction port reads the SRAM; core 1's reads its ROM below 0x10000000,
// the SRAM above. Each data port reaches:
//   0x2xxxxxxx           the SRAM
//   0xdxxxxxxx           SIO, a port for each core
//   anything else        the peripherals, through soc_arbiter:
//     0x40000000-0x4007ffff the chip's registers (soc_chip), but for
//     0x40028000           IO_BANK0 (soc_io), where soc_chip reads 0, and
//     0x40070000           the UART
//     0x40080000           SPI0
//     0x40090000, 0x40098000 I2C0 and I2C1
//     0x400a8000           the PWM
//     0x400b0000           TIMER0
//     0x400d8000           the watchdog
//     0x40108000           TICKS, the watchdog's generator and TIMER0's, each
//                          answering its own registers
// The slaves read 0 outside their own data phase, so their reads are ORed, but the
// SRAM's, chosen by its data phase. A peripheral's address of none gets an error, which
// faults: the UART's atomic aliases among them, which the SoC does not have.

wire [31:0] sram_i0_hrdata, sram_i1_hrdata, rom_hrdata0, rom_hrdata1;
reg         i0_dphase_rom, i1_dphase_rom;
always @ (posedge clk or negedge rst_n_cpu0)
	if (!rst_n_cpu0)
		i0_dphase_rom <= 1'b0;
	else
		i0_dphase_rom <= i0_haddr[31:28] == 4'h0;
always @ (posedge clk or negedge rst_n_cpu1)
	if (!rst_n_cpu1)
		i1_dphase_rom <= 1'b0;
	else
		i1_dphase_rom <= i1_haddr[31:28] == 4'h0;
assign i0_hrdata = i0_dphase_rom ? rom_hrdata0 : sram_i0_hrdata;
assign i1_hrdata = i1_dphase_rom ? rom_hrdata1 : sram_i1_hrdata;

soc_rom rom (
	.clk     (clk),
	.haddr0  (i0_haddr),
	.hready0 (1'b1),
	.hrdata0 (rom_hrdata0),
	.haddr1  (i1_haddr),
	.hready1 (1'b1),
	.hrdata1 (rom_hrdata1)
);

wire d0_sel_sram = d0_haddr[31:28] == 4'h2;
wire d1_sel_sram = d1_haddr[31:28] == 4'h2;
wire d0_sel_sio  = d0_haddr[31:28] == 4'hd;
wire d1_sel_sio  = d1_haddr[31:28] == 4'hd;
wire d0_sel_xip  = d0_haddr[31:24] == 8'h10;
wire d1_sel_xip  = d1_haddr[31:24] == 8'h10;
wire d0_sel_sd   = d0_haddr[31:24] == 8'h11 || d0_haddr[31:24] == 8'h12;
wire d1_sel_sd   = d1_haddr[31:24] == 8'h11 || d1_haddr[31:24] == 8'h12;
wire d0_sel_per  = !d0_sel_sram && !d0_sel_sio && !d0_sel_xip && !d0_sel_sd;
wire d1_sel_per  = !d1_sel_sram && !d1_sel_sio && !d1_sel_xip && !d1_sel_sd;

// An exclusive access outside the SRAM, which alone has a monitor: not sent, and AHB's
// ERROR, two cycles, so that an lr.w, an sc.w or an AMO there faults. HEXOKAY low alone
// would fault an AMO only: Hazard3 takes it, for an lr.w, as a reservation not made, and
// each sc.w after it would fail, for ever.
wire d0_excl_out = d0_hexcl && !d0_sel_sram;
wire d1_excl_out = d1_hexcl && !d1_sel_sram;
reg  d0_xerr1, d0_xerr2, d1_xerr1, d1_xerr2;
always @ (posedge clk or negedge rst_n_cpu0)
	if (!rst_n_cpu0) begin
		d0_xerr1 <= 1'b0;
		d0_xerr2 <= 1'b0;
	end else begin
		d0_xerr1 <= d0_hready && d0_htrans[1] && d0_excl_out;
		d0_xerr2 <= d0_xerr1;
	end
always @ (posedge clk or negedge rst_n_cpu1)
	if (!rst_n_cpu1) begin
		d1_xerr1 <= 1'b0;
		d1_xerr2 <= 1'b0;
	end else begin
		d1_xerr1 <= d1_hready && d1_htrans[1] && d1_excl_out;
		d1_xerr2 <= d1_xerr1;
	end

reg d0_dphase_sram, d1_dphase_sram;
always @ (posedge clk or negedge rst_n_cpu)
	if (!rst_n_cpu)
		d0_dphase_sram <= 1'b0;
	else if (d0_hready)
		d0_dphase_sram <= d0_htrans[1] && d0_sel_sram;
always @ (posedge clk or negedge rst_n_cpu1)
	if (!rst_n_cpu1)
		d1_dphase_sram <= 1'b0;
	else if (d1_hready)
		d1_dphase_sram <= d1_htrans[1] && d1_sel_sram;

wire [31:0] sram_d0_hrdata, sram_d1_hrdata, sio_hrdata0, sio_hrdata1;
wire [31:0] arb_hrdata0, arb_hrdata1, xarb_hrdata0, xarb_hrdata1, sarb_hrdata0,
            sarb_hrdata1;
wire        sram_hready0, sram_hready1, arb_hready0, arb_hready1;
wire        xarb_hready0, xarb_hready1, sarb_hready0, sarb_hready1;
wire        arb_hresp0, arb_hresp1, xarb_hresp0, xarb_hresp1, sarb_hresp0, sarb_hresp1;

assign d0_hready = sram_hready0 && arb_hready0 && xarb_hready0 && sarb_hready0 && !d0_xerr1;
assign d1_hready = sram_hready1 && arb_hready1 && xarb_hready1 && sarb_hready1 && !d1_xerr1;
assign d0_hresp = !d0_dphase_sram && (arb_hresp0 || xarb_hresp0 || sarb_hresp0) ||
                  d0_xerr1 || d0_xerr2;
assign d1_hresp = !d1_dphase_sram && (arb_hresp1 || xarb_hresp1 || sarb_hresp1) ||
                  d1_xerr1 || d1_xerr2;
assign d0_hrdata = d0_dphase_sram ? sram_d0_hrdata :
                   sio_hrdata0 | arb_hrdata0 | xarb_hrdata0 | sarb_hrdata0;
assign d1_hrdata = d1_dphase_sram ? sram_d1_hrdata :
                   sio_hrdata1 | arb_hrdata1 | xarb_hrdata1 | sarb_hrdata1;

// Core 1's ports idle while it is held in reset, whatever its outputs then, and in the
// cycle before.
wire       core1_live = rst_n_cpu1 && !core1_stop;
wire [1:0] d1_htrans_live = core1_live ? d1_htrans : 2'b00;
wire [1:0] i1_htrans_live = core1_live ? i1_htrans : 2'b00;

soc_sram sram (
	.clk            (clk),
	.rst_n          (rst_n_cpu),
	.live1          (rst_n_cpu1),
	.i0_haddr       (i0_haddr),
	.i0_htrans      (i0_htrans),
	.i0_hready      (1'b1),
	.i0_hrdata      (sram_i0_hrdata),
	.i1_haddr       (i1_haddr),
	.i1_htrans      (i1_htrans_live),
	.i1_hready      (1'b1),
	.i1_hrdata      (sram_i1_hrdata),
	.d0_haddr       (d0_haddr),
	.d0_hwrite      (d0_hwrite),
	.d0_htrans      (d0_sel_sram && d0_pass ? d0_htrans : 2'b00),
	.d0_hsize       (d0_hsize),
	.d0_hready      (d0_hready),
	.d0_hready_resp (sram_hready0),
	.d0_hwdata      (d0_hwdata),
	.d0_hrdata      (sram_d0_hrdata),
	.d1_haddr       (d1_haddr),
	.d1_hwrite      (d1_hwrite),
	.d1_htrans      (d1_sel_sram && d1_pass ? d1_htrans_live : 2'b00),
	.d1_hsize       (d1_hsize),
	.d1_hready      (d1_hready),
	.d1_hready_resp (sram_hready1),
	.d1_hwdata      (d1_hwdata),
	.d1_hrdata      (sram_d1_hrdata)
);

// The SRAM's global exclusive monitor: an sc.w or the write of an AMO that fails is
// hidden from the SRAM (pass low).
wire d0_pass, d1_pass;

soc_monitor monitor (
	.clk      (clk),
	.rst_n0   (rst_n_cpu0),
	.rst_n1   (rst_n_cpu1),
	.sel0     (d0_sel_sram),
	.haddr0   (d0_haddr),
	.htrans0  (d0_htrans),
	.hwrite0  (d0_hwrite),
	.hexcl0   (d0_hexcl),
	.hready0  (d0_hready),
	.pass0    (d0_pass),
	.hexokay0 (d0_hexokay),
	.sel1     (d1_sel_sram),
	.haddr1   (d1_haddr),
	.htrans1  (d1_htrans_live),
	.hwrite1  (d1_hwrite),
	.hexcl1   (d1_hexcl),
	.hready1  (d1_hready),
	.pass1    (d1_pass),
	.hexokay1 (d1_hexokay)
);

wire [31:0] sio_gpio, pins_in, pwm_sel, pwm_level;
wire [7:0]  pwm_a, pwm_b;

soc_sio sio (
	.clk      (clk),
	.rst_n    (rst_n_cpu),
	.hsel0    (d0_sel_sio && !d0_excl_out),
	.haddr0   (d0_haddr),
	.hwrite0  (d0_hwrite),
	.htrans0  (d0_htrans),
	.hready0  (d0_hready),
	.hwdata0  (d0_hwdata),
	.hrdata0  (sio_hrdata0),
	.hsel1    (d1_sel_sio && !d1_excl_out),
	.haddr1   (d1_haddr),
	.hwrite1  (d1_hwrite),
	.htrans1  (d1_htrans_live),
	.hready1  (d1_hready),
	.hwdata1  (d1_hwdata),
	.hrdata1  (sio_hrdata1),
	.pins     (pins | gpio),
	.pins_in  (pins_in),
	.gpio     (sio_gpio),
	.soft_irq (sio_soft_irq)
);

// The pads: a pin IO_BANK0 gives to PWM carries its slice's channel, pin n the slice
// n / 2 of 0 to 7, A if n is even, B if odd, as the RP2350's GPIO 0 to 31; any other
// carries what SIO drives.
assign pwm_level = {4{pwm_b[7], pwm_a[7], pwm_b[6], pwm_a[6], pwm_b[5], pwm_a[5],
                      pwm_b[4], pwm_a[4], pwm_b[3], pwm_a[3], pwm_b[2], pwm_a[2],
                      pwm_b[1], pwm_a[1], pwm_b[0], pwm_a[0]}};
assign gpio = pwm_sel & pwm_level | ~pwm_sel & sio_gpio;

// The peripherals' bus.
wire [31:0] p_haddr, p_hwdata;
wire        p_hwrite, p_hready;
wire [1:0]  p_htrans;
wire        p_hready_resp, p_hresp;
wire [31:0] p_hrdata;

soc_arbiter arbiter (
	.clk           (clk),
	.rst_n         (rst_n_cpu),
	.live1         (rst_n_cpu1),
	.hsel0         (d0_sel_per && !d0_excl_out),
	.haddr0        (d0_haddr),
	.hwrite0       (d0_hwrite),
	.hsize0        (d0_hsize),
	.htrans0       (d0_htrans),
	.hready0       (d0_hready),
	.hwdata0       (d0_hwdata),
	.hready_resp0  (arb_hready0),
	.hresp0        (arb_hresp0),
	.hrdata0       (arb_hrdata0),
	.hsel1         (d1_sel_per && !d1_excl_out),
	.haddr1        (d1_haddr),
	.hwrite1       (d1_hwrite),
	.hsize1        (d1_hsize),
	.htrans1       (d1_htrans_live),
	.hready1       (d1_hready),
	.hwdata1       (d1_hwdata),
	.hready_resp1  (arb_hready1),
	.hresp1        (arb_hresp1),
	.hrdata1       (arb_hrdata1),
	.m_haddr       (p_haddr),
	.m_hwrite      (p_hwrite),
	.m_hsize       (),
	.m_htrans      (p_htrans),
	.m_hready      (p_hready),
	.m_hwdata      (p_hwdata),
	.m_hready_resp (p_hready_resp),
	.m_hresp       (p_hresp),
	.m_hrdata      (p_hrdata)
);

// The memory buses, each shared through its own soc_arbiter, so that a read of the
// flash, some 132 cycles, holds neither the SDRAM nor the peripherals for the other
// core: the XIP (soc_qmi), and the SDRAM (soc_sdram), at offset 0 of it for 0x11000000.
wire [31:0] x_haddr, x_hwdata, x_hrdata, s_haddr, s_hwdata, s_hrdata;
wire        x_hwrite, x_hready, x_hready_resp, x_hresp;
wire        s_hwrite, s_hready, s_hready_resp, s_hresp;
wire [1:0]  x_htrans, s_htrans;
wire [2:0]  s_hsize;

soc_arbiter xip_arbiter (
	.clk           (clk),
	.rst_n         (rst_n_cpu),
	.live1         (rst_n_cpu1),
	.hsel0         (d0_sel_xip && !d0_excl_out),
	.haddr0        (d0_haddr),
	.hwrite0       (d0_hwrite),
	.hsize0        (d0_hsize),
	.htrans0       (d0_htrans),
	.hready0       (d0_hready),
	.hwdata0       (d0_hwdata),
	.hready_resp0  (xarb_hready0),
	.hresp0        (xarb_hresp0),
	.hrdata0       (xarb_hrdata0),
	.hsel1         (d1_sel_xip && !d1_excl_out),
	.haddr1        (d1_haddr),
	.hwrite1       (d1_hwrite),
	.hsize1        (d1_hsize),
	.htrans1       (d1_htrans_live),
	.hready1       (d1_hready),
	.hwdata1       (d1_hwdata),
	.hready_resp1  (xarb_hready1),
	.hresp1        (xarb_hresp1),
	.hrdata1       (xarb_hrdata1),
	.m_haddr       (x_haddr),
	.m_hwrite      (x_hwrite),
	.m_hsize       (),
	.m_htrans      (x_htrans),
	.m_hready      (x_hready),
	.m_hwdata      (x_hwdata),
	.m_hready_resp (x_hready_resp),
	.m_hresp       (x_hresp),
	.m_hrdata      (x_hrdata)
);

soc_arbiter sdram_arbiter (
	.clk           (clk),
	.rst_n         (rst_n_cpu),
	.live1         (rst_n_cpu1),
	.hsel0         (d0_sel_sd && !d0_excl_out),
	.haddr0        (d0_haddr),
	.hwrite0       (d0_hwrite),
	.hsize0        (d0_hsize),
	.htrans0       (d0_htrans),
	.hready0       (d0_hready),
	.hwdata0       (d0_hwdata),
	.hready_resp0  (sarb_hready0),
	.hresp0        (sarb_hresp0),
	.hrdata0       (sarb_hrdata0),
	.hsel1         (d1_sel_sd && !d1_excl_out),
	.haddr1        (d1_haddr),
	.hwrite1       (d1_hwrite),
	.hsize1        (d1_hsize),
	.htrans1       (d1_htrans_live),
	.hready1       (d1_hready),
	.hwdata1       (d1_hwdata),
	.hready_resp1  (sarb_hready1),
	.hresp1        (sarb_hresp1),
	.hrdata1       (sarb_hrdata1),
	.m_haddr       (s_haddr),
	.m_hwrite      (s_hwrite),
	.m_hsize       (s_hsize),
	.m_htrans      (s_htrans),
	.m_hready      (s_hready),
	.m_hwdata      (s_hwdata),
	.m_hready_resp (s_hready_resp),
	.m_hresp       (s_hresp),
	.m_hrdata      (s_hrdata)
);

// The SDRAM's own reset, the board's alone, synchronised: it is initialised once, and
// refreshed across the cores' and the debugger's resets, which keep its contents.
wire rst_n_mem;
hazard3_reset_sync mem_reset_sync (
	.clk       (clk),
	.rst_n_in  (rst_n),
	.rst_n_out (rst_n_mem)
);

soc_sdram #(.KHZ(SOC_KHZ)) sdram (
	.clk         (clk),
	.rst_n       (rst_n_mem),
	.hsel        (1'b1),
	.haddr       ({s_haddr[31:25], !s_haddr[24], s_haddr[23:0]}),   // 0x11000000 at 0
	.hwrite      (s_hwrite),
	.hsize       (s_hsize),
	.htrans      (s_htrans),
	.hready      (s_hready),
	.hwdata      (s_hwdata),
	.hready_resp (s_hready_resp),
	.hresp       (s_hresp),
	.hrdata      (s_hrdata),
	.sd_cke      (sdram_cke),
	.sd_csn      (sdram_csn),
	.sd_rasn     (sdram_rasn),
	.sd_casn     (sdram_casn),
	.sd_wen      (sdram_wen),
	.sd_ba       (sdram_ba),
	.sd_a        (sdram_a),
	.sd_dqm      (sdram_dqm),
	.sd_dq_o     (sdram_dq_o),
	.sd_dq_oe    (sdram_dq_oe),
	.sd_dq_i     (sdram_dq_i)
);

wire p_sel_chip = p_haddr[31:19] == 13'h0800 && p_haddr[18:16] != 3'b111;
wire p_sel_uart = p_haddr[31:12] == 20'h40070;
wire p_sel_i2c0 = p_haddr[31:12] == 20'h40090;
wire p_sel_i2c1 = p_haddr[31:12] == 20'h40098;
wire p_sel_wd   = p_haddr[31:14] == 18'h10036 || p_haddr[31:14] == 18'h10042;
wire p_sel_tim  = p_haddr[31:14] == 18'h1002c || p_haddr[31:14] == 18'h10042;
wire p_sel_qmi  = p_haddr[31:14] == 18'h10034;

// IO_BANK0, SPI0 and the PWM, gathered: one name in each of the bus's sums below.
wire p_sel_io  = p_haddr[31:14] == 18'h1000a;
wire p_sel_spi = p_haddr[31:14] == 18'h10020;
wire p_sel_pwm = p_haddr[31:14] == 18'h1002a;
wire p_sel_gpio = p_sel_io || p_sel_spi || p_sel_pwm;
wire [31:0] io_hrdata, spi_hrdata, pwm_hrdata;
wire        io_hready, spi_hready, pwm_hready;
wire        io_hresp, spi_hresp, pwm_hresp;
wire [31:0] gpio_hrdata = io_hrdata | spi_hrdata | pwm_hrdata;
wire        gpio_hready = io_hready && spi_hready && pwm_hready;
wire        gpio_hresp = io_hresp || spi_hresp || pwm_hresp;

wire [31:0] chip_hrdata, uart_hrdata, i2c0_hrdata, i2c1_hrdata, wd_hrdata, tim_hrdata,
            qmi_hrdata;
wire        chip_hready, uart_hready, i2c0_hready, i2c1_hready, wd_hready, tim_hready,
            qmi_hready;
wire        chip_hresp, uart_hresp, i2c0_hresp, i2c1_hresp, wd_hresp, tim_hresp,
            qmi_hresp;
reg         none_err1, none_err2;
assign p_hready_resp = chip_hready && uart_hready && i2c0_hready && i2c1_hready &&
                       wd_hready && tim_hready && qmi_hready && gpio_hready && !none_err1;
assign p_hresp = chip_hresp || uart_hresp || i2c0_hresp || i2c1_hresp || wd_hresp ||
                 tim_hresp || qmi_hresp || gpio_hresp || none_err1 || none_err2;

// An address of none of them: AHB's ERROR response, two cycles, the first with HREADY
// low, so that a load or a store there faults instead of reading 0 or vanishing.
wire p_sel_none = !(p_sel_chip || p_sel_uart || p_sel_i2c0 || p_sel_i2c1 || p_sel_wd ||
                    p_sel_tim || p_sel_qmi || p_sel_gpio);
always @ (posedge clk or negedge rst_n_cpu)
	if (!rst_n_cpu) begin
		none_err1 <= 1'b0;
		none_err2 <= 1'b0;
	end else begin
		none_err1 <= p_hready && p_htrans[1] && p_sel_none;
		none_err2 <= none_err1;
	end
assign p_hrdata = chip_hrdata | uart_hrdata | i2c0_hrdata | i2c1_hrdata | wd_hrdata |
                  tim_hrdata | qmi_hrdata | gpio_hrdata;

soc_qmi qmi (
	.clk           (clk),
	.rst_n         (rst_n_cpu),
	.hsel          (p_sel_qmi),
	.haddr         (p_haddr),
	.hwrite        (p_hwrite),
	.htrans        (p_htrans),
	.hready        (p_hready),
	.hwdata        (p_hwdata),
	.hready_resp   (qmi_hready),
	.hresp         (qmi_hresp),
	.hrdata        (qmi_hrdata),
	.x_hsel        (1'b1),
	.x_haddr       (x_haddr),
	.x_hwrite      (x_hwrite),
	.x_htrans      (x_htrans),
	.x_hready      (x_hready),
	.x_hready_resp (x_hready_resp),
	.x_hresp       (x_hresp),
	.x_hrdata      (x_hrdata),
	.csn           (flash_csn),
	.sck           (flash_sck),
	.mosi          (flash_mosi),
	.miso          (flash_miso)
);

wire [1:0] i2c_held;
wire       pwm_held, spi_held;

soc_chip chip (
	.clk         (clk),
	.rst_n       (rst_n_cpu),
	.hsel        (p_sel_chip),
	.haddr       (p_haddr),
	.hwrite      (p_hwrite),
	.htrans      (p_htrans),
	.hready      (p_hready),
	.hwdata      (p_hwdata),
	.hready_resp (chip_hready),
	.hresp       (chip_hresp),
	.hrdata      (chip_hrdata),
	.i2c_held    (i2c_held),
	.pwm_held    (pwm_held),
	.spi_held    (spi_held),
	.proc1_off   (proc1_off)
);

soc_io #(.PINS(PINS)) io (
	.clk         (clk),
	.rst_n       (rst_n_cpu),
	.hsel        (p_sel_io),
	.haddr       (p_haddr),
	.hwrite      (p_hwrite),
	.htrans      (p_htrans),
	.hready      (p_hready),
	.hwdata      (p_hwdata),
	.hready_resp (io_hready),
	.hresp       (io_hresp),
	.hrdata      (io_hrdata),
	.pins_in     (pins_in),
	.pad_out     (gpio),
	.pwm_sel     (pwm_sel),
	.irq         (io_irq)
);

soc_pwm #(
	.WEIGHT (PWM_WEIGHT),
	.SLICES (PWM_SLICES)
) pwm (
	.clk         (clk),
	.rst_n       (rst_n_cpu),
	.held        (pwm_held),
	.hsel        (p_sel_pwm),
	.haddr       (p_haddr),
	.hwrite      (p_hwrite),
	.htrans      (p_htrans),
	.hready      (p_hready),
	.hwdata      (p_hwdata),
	.hready_resp (pwm_hready),
	.hresp       (pwm_hresp),
	.hrdata      (pwm_hrdata),
	.a           (pwm_a),
	.b           (pwm_b),
	.irq         (pwm_irq)
);

soc_spi spi0 (
	.clk         (clk),
	.rst_n       (rst_n_cpu),
	.held        (spi_held),
	.hsel        (p_sel_spi),
	.haddr       (p_haddr),
	.hwrite      (p_hwrite),
	.htrans      (p_htrans),
	.hready      (p_hready),
	.hwdata      (p_hwdata),
	.hready_resp (spi_hready),
	.hresp       (spi_hresp),
	.hrdata      (spi_hrdata),
	.sck         (spi_sck),
	.tx          (spi_tx),
	.csn         (spi_csn),
	.rx          (spi_rx)
);

soc_uart #(
	.IBRD_RESET (UART_DIV64 / 64),
	.FBRD_RESET (UART_DIV64 % 64)
) uart (
	.clk         (clk),
	.rst_n       (rst_n_cpu),
	.hsel        (p_sel_uart),
	.haddr       (p_haddr),
	.hwrite      (p_hwrite),
	.htrans      (p_htrans),
	.hready      (p_hready),
	.hwdata      (p_hwdata),
	.hready_resp (uart_hready),
	.hresp       (uart_hresp),
	.hrdata      (uart_hrdata),
	.irq         (uart_irq),
	.tx          (uart_tx),
	.rx          (uart_rx)
);

soc_i2c #(.WEIGHT(I2C_WEIGHT)) i2c0 (
	.clk         (clk),
	.rst_n       (rst_n_cpu),
	.held        (i2c_held[0]),
	.hsel        (p_sel_i2c0),
	.haddr       (p_haddr),
	.hwrite      (p_hwrite),
	.htrans      (p_htrans),
	.hready      (p_hready),
	.hwdata      (p_hwdata),
	.hready_resp (i2c0_hready),
	.hresp       (i2c0_hresp),
	.hrdata      (i2c0_hrdata),
	.scl_low     (i2c_scl_low[0]),
	.sda_low     (i2c_sda_low[0]),
	.scl_in      (i2c_scl_in[0]),
	.sda_in      (i2c_sda_in[0])
);

soc_i2c #(.WEIGHT(I2C_WEIGHT)) i2c1 (
	.clk         (clk),
	.rst_n       (rst_n_cpu),
	.held        (i2c_held[1]),
	.hsel        (p_sel_i2c1),
	.haddr       (p_haddr),
	.hwrite      (p_hwrite),
	.htrans      (p_htrans),
	.hready      (p_hready),
	.hwdata      (p_hwdata),
	.hready_resp (i2c1_hready),
	.hresp       (i2c1_hresp),
	.hrdata      (i2c1_hrdata),
	.scl_low     (i2c_scl_low[1]),
	.sda_low     (i2c_sda_low[1]),
	.scl_in      (i2c_scl_in[1]),
	.sda_in      (i2c_sda_in[1])
);

soc_watchdog #(.KHZ(SOC_KHZ)) wd (
	.clk         (clk),
	.rst_n       (rst_n_wd),
	.hsel        (p_sel_wd),
	.haddr       (p_haddr),
	.hwrite      (p_hwrite),
	.htrans      (p_htrans),
	.hready      (p_hready),
	.hwdata      (p_hwdata),
	.hready_resp (wd_hready),
	.hresp       (wd_hresp),
	.hrdata      (wd_hrdata),
	.halted      (hart_halted[0]),
	.halted1     (hart_halted[1]),
	.reset_req   (wd_reset_req)
);

soc_timer #(.KHZ(SOC_KHZ)) timer0 (
	.clk         (clk),
	.rst_n       (rst_n_cpu),
	.hsel        (p_sel_tim),
	.haddr       (p_haddr),
	.hwrite      (p_hwrite),
	.htrans      (p_htrans),
	.hready      (p_hready),
	.hwdata      (p_hwdata),
	.hready_resp (tim_hready),
	.hresp       (tim_hresp),
	.hrdata      (tim_hrdata),
	.halted      (hart_halted[0]),
	.halted1     (hart_halted[1]),
	.irq         (timer_irq)
);

endmodule

