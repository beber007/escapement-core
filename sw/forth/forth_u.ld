/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** Escapement Forth in U-mode on the SoC (docs/umode.md, "The PMP on the FPGA"): the SRAM
** holds the code, the read-only data, the kernel's data and the M-mode stack, which
** U-mode may read and run but not write, then its last UDATA bytes, a NAPOT region of
** their own (the Makefile gives UDATA, by SDRAM=): the U-mode stack at their bottom,
** then the Forth's data, which U-mode may read and write but not run. An overflow of the
** U-mode stack runs into the kernel's part and faults. The dictionary, its code and its
** names, FORTH_KEEP (the Makefile), lie in the SDRAM, which ForthInit fills in itself:
** nothing loads them, and U-mode may read and write its first 16 MiB, not run them.
*/
ENTRY(_start)
MEMORY {
    SRAM (rwx) : ORIGIN = 0x20000000, LENGTH = 64K
    SDRAM (rw) : ORIGIN = 0x11000000, LENGTH = 16M
}
USTACK = 4K;
SECTIONS
{
    .text : { KEEP(*(.entry)) *(.text*) *(.rodata*) *(.srodata*) _etext = .; } > SRAM
    .data : { EXCLUDE_FILE(*forth.o *slots.o *platform_core.o) *(.data* .sdata*) } > SRAM
    .bss  : { EXCLUDE_FILE(*forth.o *slots.o *platform_core.o) *(.sbss* .bss* COMMON) } > SRAM
    _kernel_end = .;
    _stack_top = ORIGIN(SRAM) + LENGTH(SRAM) - UDATA;
    .ustack _stack_top (NOLOAD) : { . += USTACK; } > SRAM
    _ustack_top = ADDR(.ustack) + USTACK;
    .udata : { *(.data* .sdata*) } > SRAM
    .ubss  : { *(.sbss* .bss* COMMON) } > SRAM
    _udata_end = .;
    .sdram (NOLOAD) : { *(.sdram*) } > SDRAM
}
ASSERT(UDATA == 0x2000 || UDATA == 0x8000, "forth_u.ld: UDATA, a NAPOT region, 8 or 32 KiB")
ASSERT(_stack_top - _kernel_end >= 0x800, "forth_u.ld: under 2 KiB left for the M-mode stack")
