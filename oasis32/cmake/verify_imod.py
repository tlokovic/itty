#!/usr/bin/env python3
"""Verify a compiled Itty PIC `.imod` ELF and flat binary.

Enforces:
  - Zero non-empty `.bss` (SHT_NOBITS) sections
  - Zero `.got*` sections and zero ELF relocation sections (SHT_REL/SHT_RELA)
  - Valid `"IMOD"` header magic, mod_id in 1..255, fn_count in 1..256
  - 16-byte-aligned `total_size == len(imod_bytes)`
  - Every `fn_offs[i]` (and non-zero `init_off`) within [hdr_end, total_size)
    and 2-byte aligned (valid RV32IMAC instruction target).
"""

import os
import struct
import sys

IMOD_MAGIC = 0x444F4D49  # "IMOD" LE
IMOD_HDR_SIZE = 20

SHT_RELA = 4
SHT_NOBITS = 8
SHT_REL = 9


def fail(msg: str) -> None:
    print(f"[verify_imod] ERROR: {msg}", file=sys.stderr)
    sys.exit(1)


def check_elf(elf_path: str) -> None:
    with open(elf_path, "rb") as f:
        data = f.read()

    if len(data) < 52 or data[:4] != b"\x7fELF":
        fail(f"{elf_path}: not an ELF file")
    if data[4] != 1 or data[5] != 1:
        fail(f"{elf_path}: expected ELF32 little-endian")

    e_shoff, = struct.unpack_from("<I", data, 32)
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 46)
    if e_shoff == 0 or e_shnum == 0:
        fail(f"{elf_path}: missing section header table")

    shstr_off, shstr_sz = struct.unpack_from(
        "<II", data, e_shoff + e_shstrndx * e_shentsize + 16
    )
    shstr = data[shstr_off : shstr_off + shstr_sz]

    def sec_name(name_off: int) -> str:
        end = shstr.find(b"\x00", name_off)
        if end < 0:
            end = len(shstr)
        return shstr[name_off:end].decode("ascii", errors="replace")

    for i in range(e_shnum):
        off = e_shoff + i * e_shentsize
        sh_name, sh_type, sh_flags, sh_addr, sh_offset, sh_size = struct.unpack_from(
            "<IIIIII", data, off
        )
        name = sec_name(sh_name)
        if sh_type == SHT_NOBITS and sh_size > 0:
            fail(f"{elf_path}: non-empty NOBITS section '{name}' ({sh_size} B)")
        if sh_type in (SHT_REL, SHT_RELA) and sh_size > 0:
            fail(f"{elf_path}: unexpected relocation section '{name}' ({sh_size} B)")
        if name.startswith(".got") and sh_size > 0:
            fail(f"{elf_path}: non-empty GOT section '{name}' ({sh_size} B)")


def check_imod(imod_path: str) -> None:
    with open(imod_path, "rb") as f:
        data = f.read()

    if len(data) < IMOD_HDR_SIZE:
        fail(f"{imod_path}: truncated ({len(data)} B < {IMOD_HDR_SIZE} B)")
    if len(data) % 16 != 0:
        fail(f"{imod_path}: size {len(data)} is not 16-byte aligned")

    magic, mod_id, fn_count, total_size, init_off, state_size = struct.unpack_from(
        "<IHHIII", data, 0
    )
    if magic != IMOD_MAGIC:
        fail(f"{imod_path}: bad magic 0x{magic:08X} (expected 0x{IMOD_MAGIC:08X})")
    if not (1 <= mod_id <= 255):
        fail(f"{imod_path}: mod_id {mod_id} out of range 1..255")
    if not (1 <= fn_count <= 256):
        fail(f"{imod_path}: fn_count {fn_count} out of range 1..256")
    if total_size != len(data):
        fail(f"{imod_path}: header total_size ({total_size}) != file size ({len(data)})")

    hdr_end = IMOD_HDR_SIZE + 4 * fn_count
    if hdr_end > total_size:
        fail(f"{imod_path}: fn_offs table ({hdr_end} B) exceeds total_size ({total_size} B)")

    if init_off != 0:
        if not (hdr_end <= init_off < total_size) or (init_off & 1):
            fail(f"{imod_path}: invalid init_off 0x{init_off:X}")

    for idx in range(fn_count):
        fn_off, = struct.unpack_from("<I", data, IMOD_HDR_SIZE + 4 * idx)
        if not (hdr_end <= fn_off < total_size) or (fn_off & 1):
            fail(f"{imod_path}: invalid fn_offs[{idx}] = 0x{fn_off:X}")

    base = os.path.basename(imod_path)
    print(
        f"[imod] {base}: mod_id={mod_id}, fns={fn_count}, "
        f"state={state_size} B, size={total_size} B"
    )


def main() -> None:
    if len(sys.argv) != 3:
        fail("usage: verify_imod.py <module.elf> <module.imod>")
    check_elf(sys.argv[1])
    check_imod(sys.argv[2])


if __name__ == "__main__":
    main()
