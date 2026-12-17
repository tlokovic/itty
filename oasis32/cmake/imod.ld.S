/*
 * ============================================================================
 * Itty PIC Native Extension Module Linker Script (`imod.ld.S`)
 * ============================================================================
 * Links a base-0, zero-`.bss`, zero-relocation flat `.imod` binary:
 *   - `.imod_hdr` at offset 0x00000000 (20 B fixed header + fn_offs[fn_count])
 *   - `.text`, `.rodata`, `.data` packed tightly, padded to 16-byte alignment
 *   - `_imod_total_size` exported for the header's `total_size` word
 *   - Asserts SIZEOF(.bss) == 0 and SIZEOF(.got) == 0 at link time
 *
 * MUST be compiled and linked with `-mno-relax -Wl,--no-relax` so `la` stays
 * strictly PC-relative (`auipc` + `addi`) instead of relaxing to `zero`.
 * ============================================================================
 */

ENTRY(_imod_hdr)

SECTIONS
{
    . = 0x00000000;
    PROVIDE(_imod_base = .);

    .imod_hdr : ALIGN(4)
    {
        KEEP(*(.imod_hdr))
    }

    .text : ALIGN(4)
    {
        *(.text .text.*)
    }

    .rodata : ALIGN(4)
    {
        *(.rodata .rodata.* .srodata .srodata.*)
    }

    .data : ALIGN(4)
    {
        *(.data .data.* .sdata .sdata.*)
        . = ALIGN(16);
    }

    /* Ensure the flat binary ends on a 16-byte boundary even if .data is empty */
    .imod_pad :
    {
        . = ALIGN(16);
        _imod_total_size = .;
    }

    .got : { *(.got .got.*) }
    .bss (NOLOAD) : { *(.bss .bss.* .sbss .sbss.* COMMON) }

    ASSERT(SIZEOF(.bss) == 0, ".imod modules must have zero .bss (use state_size in IMOD header)")
    ASSERT(SIZEOF(.got) == 0, ".imod modules must have zero .got entries (no GOT relocations)")

    /DISCARD/ :
    {
        *(.comment)
        *(.note.*)
        *(.riscv.attributes)
        *(.eh_frame*)
    }
}
