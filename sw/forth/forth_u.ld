/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** Escapement Forth in U-mode on the SoC (docs/umode.md, "The PMP on the FPGA"), over
** Escapement's kernel, whose names its own RP2350_SRAM.ld gives too: the SRAM holds the
** code, the read-only data, the kernel's data, the stack's guard, 1 KiB aligned on its
** size, and the M-mode stack, which U-mode may read and run but not write, then its last
** UDATA bytes, a NAPOT region of their own (the Makefile gives UDATA, by SDRAM=): the
** U-mode stack at their bottom, then the Forth's data, which U-mode may read and write
** but not run. An overflow of the U-mode stack runs into the kernel's part and faults.
** The dictionary, its code and its names, FORTH_KEEP (the Makefile), lie in the SDRAM,
** which ForthInit fills in itself: nothing loads them, and U-mode may read and write
** them, not run them.
*/
ENTRY(_OSRamEntry)
MEMORY {
    SRAM (rwx) : ORIGIN = 0x20000000, LENGTH = 64K
    SDRAM (rw) : ORIGIN = 0x11000000, LENGTH = 16M
}
USTACK = 4K;
SECTIONS
{
    .text :
    {
        KEEP(*(.ram_entry)) KEEP(*(.image_def)) KEEP(*(.text._OSVectorTable))
        *(.text*) *(.rodata*) *(.srodata*)
        . = ALIGN(4);
        _etext = .;
    } > SRAM
    .data :
    {
        . = ALIGN(4);
        _data = .;
        EXCLUDE_FILE(*forth.o *slots.o *platform_core.o) *(.data* .sdata*)
        . = ALIGN(4);
        _edata = .;
    } > SRAM
    _sidata = LOADADDR(.data);
    .bss :
    {
        . = ALIGN(4);
        _bss = .;
        EXCLUDE_FILE(*forth.o *slots.o *platform_core.o) *(.sbss* .bss* COMMON)
        . = ALIGN(4);
        _ebss = .;
    } > SRAM
    .stack_guard (NOLOAD) :
    {
        . = ALIGN(1024);
        _OSStackGuard = .;
        . += 1024;
        _OSStackGuardEnd = .;
    } > SRAM
    _OSEndRAM = ORIGIN(SRAM) + LENGTH(SRAM) - UDATA;
    .ustack _OSEndRAM (NOLOAD) : { . += USTACK; } > SRAM
    _ustack_top = ADDR(.ustack) + USTACK;
    .udata : { *(.data* .sdata*) } > SRAM
    .ubss  :
    {
        . = ALIGN(4);
        _ubss = .;
        *(.sbss* .bss* COMMON)
        . = ALIGN(4);
        _eubss = .;
    } > SRAM
    .sdram (NOLOAD) : { *(.sdram*) } > SDRAM
}
ASSERT(UDATA == 0x2000 || UDATA == 0x8000, "forth_u.ld: UDATA, a NAPOT region, 8 or 32 KiB")
ASSERT(_OSEndRAM - _OSStackGuardEnd >= 0x800, "forth_u.ld: under 2 KiB of M-mode stack")
