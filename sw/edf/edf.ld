/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0. */
ENTRY(_start)
MEMORY { SRAM (rwx) : ORIGIN = 0x20000000, LENGTH = 512K }
SECTIONS
{
    .text : { KEEP(*(.entry)) *(.text*) *(.rodata*) *(.srodata*) _etext = .; } > SRAM
    .data : { *(.data*) *(.sdata*) } > SRAM
    .bss  : { *(.sbss*) *(.bss*) *(COMMON) } > SRAM
    /* __sram_size: the SRAM of a smaller memory, as the board's SoC (Makefile, fpga). */
    _stack_top = ORIGIN(SRAM) + (DEFINED(__sram_size) ? __sram_size : LENGTH(SRAM));
}
