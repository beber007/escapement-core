// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// Hazard3 as on the RP2350: the values of the RP2350 datasheet, 3.8.8, table 387
// (release 9, built 2026-11-19, f6dffdf503a8). Two values are the bench's, not the chip's:
//
// - RESET_VECTOR: the bench starts an image at 0x20000000, and refuses one whose entry
//   is elsewhere; the chip runs its bootrom, which finds the image's IMAGE_DEF and
//   jumps to its entry (5.9.3).
// - MTVEC_INIT: not in the table; the image writes mtvec before enabling interrupts.

localparam RESET_VECTOR        = 32'h20000000;
localparam MTVEC_INIT          = 32'h00000000;
localparam EXTENSION_A         = 1;
localparam EXTENSION_C         = 1;
localparam EXTENSION_M         = 1;
localparam EXTENSION_ZBA       = 1;
localparam EXTENSION_ZBB       = 1;
localparam EXTENSION_ZBC       = 0;
localparam EXTENSION_ZBS       = 1;
localparam EXTENSION_ZBKB      = 1;
localparam EXTENSION_ZCB       = 1;
localparam EXTENSION_ZCMP      = 1;
localparam EXTENSION_ZIFENCEI  = 1;
localparam EXTENSION_XH3BEXTM  = 1;
localparam EXTENSION_XH3IRQ    = 1;
localparam EXTENSION_XH3PMPM   = 1;
localparam EXTENSION_XH3POWER  = 1;
localparam CSR_M_MANDATORY     = 1;
localparam CSR_M_TRAP          = 1;
localparam CSR_COUNTER         = 1;
localparam U_MODE              = 1;
localparam PMP_REGIONS         = 11;
localparam PMP_GRAIN           = 3;
`ifdef ESCAPEMENT_FPGA
// On the FPGA regions 4 to 7 are off for good, their checks gone: Escapement's stack
// guard takes region 0 (fpga/README.md).
localparam PMP_HARDWIRED       = 11'h7f0;
`else
localparam PMP_HARDWIRED       = 11'h700;
`endif
// 3.8.8.1: regions 8 to 10, NAPOT, U-mode RWX, unlocked: the ROM, 0x00000000 to
// 0x0fffffff, the peripherals, 0x40000000 to 0x5fffffff, and SIO, 0xd0000000 to
// 0xdfffffff (PMPADDR8, 9 and 10 read 0x01ffffff, 0x13ffffff and 0x35ffffff).
// On the FPGA they are off: they would open the ROM, the peripherals and SIO to U-mode,
// which the SoC keeps for its own regions (docs/umode.md). Machine mode does not use
// them.
localparam PMP_HARDWIRED_ADDR  = {32'h35ffffff, 32'h13ffffff, 32'h01ffffff, {8{32'h0}}};
`ifdef ESCAPEMENT_FPGA
localparam PMP_HARDWIRED_CFG   = {11{8'h00}};
`else
localparam PMP_HARDWIRED_CFG   = {8'h1f, 8'h1f, 8'h1f, {8{8'h00}}};
`endif
localparam DEBUG_SUPPORT       = 1;
`ifdef ESCAPEMENT_FPGA
// Two on the FPGA, its code all in SRAM, where the debugger's breakpoints are software's.
localparam BREAKPOINT_TRIGGERS = 2;
`else
localparam BREAKPOINT_TRIGGERS = 4;
`endif
`ifdef ESCAPEMENT_EDF
// escapement-core's scheduler (hazard3_edf.v, docs/edf.md), in tb-edf only: 16 more
// interrupts, 64 to 79, for its levels of preemption.
localparam NUM_IRQS            = 80;
localparam EXTENSION_XH3EDF    = 1;
localparam EDF_IRQ_BASE        = 64;
`else
localparam NUM_IRQS            = 52;
localparam EXTENSION_XH3EDF    = 0;
localparam EDF_IRQ_BASE        = 0;
`endif
localparam EDF_SLOTS           = 8;
`ifndef EDF_BUDGET_BITS
`define EDF_BUDGET_BITS 24
`endif
localparam EDF_BUDGET_BITS     = `EDF_BUDGET_BITS;
`ifdef ESCAPEMENT_DM
// Its deadline-monotonic priorities, which software turns on (EDFCTRL bit 3).
localparam EDF_DM              = 1;
`else
localparam EDF_DM              = 0;
`endif
`ifdef ESCAPEMENT_MK
// Its (m,k)-firm slots, which software turns on (EDFMK, docs/mk-firm.md).
localparam EDF_MK              = 1;
`else
localparam EDF_MK              = 0;
`endif
`ifdef ESCAPEMENT_WINDOWS
// escapement-core's windows of registers, in tb-edfw only (docs/edf.md).
localparam REGFILE_WINDOWS     = 16;
`else
localparam REGFILE_WINDOWS     = 1;
`endif
localparam IRQ_PRIORITY_BITS   = 4;
localparam IRQ_INPUT_BYPASS    = {NUM_IRQS{1'b1}};
`ifdef ESCAPEMENT_FPGA
// The SoC drives TIMER0's four alarms, lines 0 to 3, the PWM's wrap, 8, the pins'
// events, 21, UART0's, 33, and the scheduler its 16; the six spare lines, 46 to 51, are
// kept for software to force (Escapement's soft timer is 46). The RP2350's other lines
// have no logic there (fpga/README.md).
localparam IRQ_IMPLEMENTED     = {{NUM_IRQS-4{1'b0}}, 4'hf} |
                                 ({{NUM_IRQS-1{1'b0}}, 1'b1} << 8) |
                                 ({{NUM_IRQS-1{1'b0}}, 1'b1} << 21) |
                                 ({{NUM_IRQS-1{1'b0}}, 1'b1} << 33) |
                                 ({{NUM_IRQS-6{1'b0}}, 6'h3f} << 46) |
                                 ({{NUM_IRQS-16{1'b0}}, 16'hffff} << EDF_IRQ_BASE);
`else
localparam IRQ_IMPLEMENTED     = {NUM_IRQS{1'b1}};
`endif
localparam MVENDORID_VAL       = 32'h00000493;
localparam MIMPID_VAL          = 32'h86fc4e3f;
localparam MHARTID_VAL         = 32'h0;
localparam MCONFIGPTR_VAL      = 32'h0;
localparam REDUCED_BYPASS      = 0;
localparam MULDIV_UNROLL       = 2;
localparam MUL_FAST            = 1;
localparam MUL_FASTER          = 1;
localparam MULH_FAST           = 1;
localparam FAST_BRANCHCMP      = 1;
// Without a reset, the register file fits the RAM of an FPGA, which a reset of each
// word would forbid: 16 windows are 512 words (docs/edf.md, "Cost").
`ifdef ESCAPEMENT_WINDOWS
localparam RESET_REGFILE       = 0;
`elsif ESCAPEMENT_FPGA
localparam RESET_REGFILE       = 0;
`else
localparam RESET_REGFILE       = 1;
`endif
localparam BRANCH_PREDICTOR    = 1;
localparam MTVEC_WMASK         = 32'hfffffffd;
localparam W_ADDR              = 32;
localparam W_DATA              = 32;
