#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Make the flash image core 0 boots (fpga/rom.S) from an image built for the SoC's
SRAM, an ELF of sw/edf or sw/forth.

    tools/mkflash.py sw/edf/build-fpga/LatencyEDFW.elf build/boot.bin
    openFPGALoader -b ulx3s -f -o 0x400000 build/boot.bin

The image is its loadable segments from 0x20000000 to their end in memory, .bss
included as zeros, since the ROM copies it whole and no _start clears it; at most the
SRAM's 64 KiB. Before it, a header of four words: the magic "ESCB", the image's size in
bytes, its entry point, and the FNV-1a sum of the size, the entry point and the image's
words (each word xored, then multiplied by 16777619, from 2166136261), as the ROM checks
it. It goes at 0x400000 in the flash,
after the bitstream (fpga/README.md, "Booting from the flash").
"""

import struct
import sys

SRAM, SRAM_SIZE = 0x20000000, 0x10000
MAGIC = 0x42435345   # "ESCB"


def image(elf):
    with open(elf, "rb") as f:
        data = f.read()
    if data[:4] != b"\x7fELF" or data[4] != 1 or data[18] != 243:
        sys.exit(f"mkflash.py: {elf}: not a 32-bit RISC-V ELF")
    entry, phoff = struct.unpack_from("<2I", data, 24)
    phnum, = struct.unpack_from("<H", data, 44)
    out = bytearray()
    for i in range(phnum):
        kind, offset, _, paddr, filesz, memsz = struct.unpack_from("<6I", data, phoff + 32 * i)
        if kind != 1 or memsz == 0 or filesz == 0 and paddr >> 24 in (0x11, 0x12):
            continue    # nothing, or the SDRAM's, which the image fills in itself
        if paddr < SRAM or paddr + memsz > SRAM + SRAM_SIZE:
            sys.exit(f"mkflash.py: {elf}: a segment at 0x{paddr:08x}, {memsz} bytes, "
                     "not in the SRAM's 64 KiB")
        end = paddr - SRAM + memsz
        if len(out) < end:
            out += bytes(end - len(out))
        out[paddr - SRAM:paddr - SRAM + filesz] = data[offset:offset + filesz]
        out[paddr - SRAM + filesz:end] = bytes(memsz - filesz)
    out += bytes(-len(out) % 4)
    if not out:
        sys.exit(f"mkflash.py: {elf}: nothing to load")
    return entry, bytes(out)


def fnv(words):
    h = 2166136261
    for w in words:
        h = ((h ^ w) * 16777619) & 0xffffffff
    return h


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__.split("\n\n")[1])
    entry, body = image(sys.argv[1])
    words = struct.unpack(f"<{len(body) // 4}I", body)
    header = struct.pack("<4I", MAGIC, len(body), entry, fnv((len(body), entry) + words))
    with open(sys.argv[2], "wb") as f:
        f.write(header + body)
    print(f"{sys.argv[2]}: {len(body)} bytes, entry 0x{entry:08x}")


if __name__ == "__main__":
    main()
