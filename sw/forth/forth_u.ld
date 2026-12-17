/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** Escapement Forth in U-mode on the SoC (docs/umode.md, "The PMP on the FPGA"): the low
** 32 KiB hold the code, the read-only data, the kernel's data and the M-mode stack, which
** U-mode may read and run but not write; the high 32 KiB the U-mode stack, at their
** bottom, then the Forth's data, which U-mode may read and write but not run. An overflow
** of the U-mode stack runs into the low half and faults. The dictionary, its code and its
** names, FORTH_KEEP (the Makefile), lie in the SDRAM, which ForthInit fills in itself:
** nothing loads them, and U-mode may read and write its first 16 MiB, not run them.
*/
ENTRY(_start)
MEMORY {
    LOW  (rx) : ORIGIN = 0x20000000, LENGTH = 32K
    HIGH (rw) : ORIGIN = 0x20008000, LENGTH = 32K
    SDRAM (rw) : ORIGIN = 0x11000000, LENGTH = 16M
}
USTACK = 4K;
SECTIONS
{
    .text : { KEEP(*(.entry)) *(.text*) *(.rodata*) *(.srodata*) _etext = .; } > LOW
    .data : { EXCLUDE_FILE(*forth.o *slots.o *platform_core.o) *(.data* .sdata*) } > LOW
    .bss  : { EXCLUDE_FILE(*forth.o *slots.o *platform_core.o) *(.sbss* .bss* COMMON) } > LOW
    _stack_top = ORIGIN(HIGH);
    .ustack (NOLOAD) : { . += USTACK; } > HIGH
    _ustack_top = ADDR(.ustack) + USTACK;
    .udata : { *(.data* .sdata*) } > HIGH
    .ubss  : { *(.sbss* .bss* COMMON) } > HIGH
    _udata_end = .;
    .sdram (NOLOAD) : { *(.sdram*) } > SDRAM
}
