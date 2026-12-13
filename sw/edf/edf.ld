/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0. */
ENTRY(_start)
MEMORY { SRAM (rwx) : ORIGIN = 0x20000000, LENGTH = 512K }
SECTIONS
{
    .text : { KEEP(*(.entry)) *(.text*) *(.rodata*) *(.srodata*) } > SRAM
    .data : { *(.data*) *(.sdata*) } > SRAM
    .bss  : { *(.sbss*) *(.bss*) *(COMMON) } > SRAM
    _stack_top = ORIGIN(SRAM) + LENGTH(SRAM);
}
