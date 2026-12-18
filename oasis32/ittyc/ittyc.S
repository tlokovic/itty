/*
 * ============================================================================
 * ittyc — Standalone Itty Compiler for Oasis32 DOS
 * ============================================================================
 * Usage:
 *   ittyc <src.ity> <out_exe>    Compile <src.ity> to DOS executable <out_exe>
 *   ittyc <src.ity>              Compile <src.ity> to <src> (strips ".ity")
 *
 * Reads `/lib/itty/vm_stub.bin` from OasisFS, compiles `<src.ity>` (and all
 * reachable imports) into an `"ITBC"` bytecode blob, appends it to the
 * runtime stub, stamps `payload_sz` and IEEE 802.3 `crc32` into the 32-byte
 * `OAEX` header, and writes the standalone DOS executable to OasisFS.
 * ============================================================================
 */

#include "dos_abi.h"
#include "oafs.h"
#include "path.h"
#include "itty_comp.h"

#define ITTYC_OUT_CAP           65536       /* 64 KB ITBC output buf */
#define ITTYC_SCRATCH_CAP       262144      /* 256 KB compiler scratch */
#define ITTYC_IO_CHUNK          2048        /* Yield DOS UI every 2 KB of SD I/O */

.section .bss.ittyc, "aw", @nobits
.balign 16
ittyc_disk:         .space  OAFS_DISK_SIZE
ittyc_file:         .space  OAFS_FILE_SIZE
ittyc_dir:          .space  OAFS_FILE_SIZE
ittyc_cwd:          .space  PATH_BUF_SIZE
ittyc_src_abs:      .space  PATH_BUF_SIZE
ittyc_out_abs:      .space  PATH_BUF_SIZE
ittyc_out_dir:      .space  PATH_BUF_SIZE
ittyc_comp_buf:     .space  PATH_COMPONENT_BUF_SIZE
ittyc_hdr_buf:      .space  DOS_EXE_HEADER_SIZE
ittyc_dec_buf:      .space  16
ittyc_crash_len:    .space  4
ittyc_crash_buf:    .space  512
.balign 16
ittyc_out_buf:      .space  ITTYC_OUT_CAP
ittyc_scratch_buf:  .space  ITTYC_SCRATCH_CAP

.section .rodata.ittyc_ops, "a", @progbits
.balign 4
_ittyc_host_ops:
    .word   _ittyc_read_file
    .word   0
    .word   _ittyc_write_error
    .word   0
    .word   0

/* ----------------------------------------------------------------------------
 * Entry Point: _start(a0 = argc, a1 = argv) -> a0 = exit_code
 * ---------------------------------------------------------------------------- */
.section .text.entry, "ax"
.global _start
.type   _start, @function
_start:
    addi    sp, sp, -48
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)
    sw      s3, 28(sp)
    sw      s4, 24(sp)
    sw      s5, 20(sp)
    sw      s6, 16(sp)
    sw      s7, 12(sp)

    mv      s0, a0                  /* argc */
    mv      s1, a1                  /* argv */

    /* Zero .bss [__bss_start, __bss_end) */
    la      t0, __bss_start
    la      t1, __bss_end
.Lcbss:
    bgeu    t0, t1, .Lcbss_done
    sw      zero, 0(t0)
    addi    t0, t0, 4
    j       .Lcbss
.Lcbss_done:

    /* Validate argc == 2 or argc == 3 */
    li      t0, 2
    blt     s0, t0, .Lc_usage
    li      t0, 3
    bgt     s0, t0, .Lc_usage

    /* Fetch DOS CWD */
    la      a0, ittyc_cwd
    li      a1, PATH_BUF_SIZE
    li      a7, DOS_GET_CWD
    ecall
    bltz    a0, .Lc_load_err

    /* Resolve src path (argv[1]) */
    la      a0, ittyc_cwd
    lw      a1, 4(s1)
    la      a2, ittyc_src_abs
    li      a3, PATH_BUF_SIZE
    call    path_resolve
    bltz    a0, .Lc_load_err

    /* Resolve or derive output path */
    li      t0, 3
    beq     s0, t0, .Lc_explicit_out

    /* argc == 2: strip trailing ".ity" from ittyc_src_abs */
    la      a0, ittyc_src_abs
    call    str_len
    li      t0, 5
    bleu    a0, t0, .Lc_usage       /* need at least "/a.ity" */
    la      t1, ittyc_src_abs
    add     t2, t1, a0
    addi    t2, t2, -4
    la      a1, str_dot_ity
    mv      a0, t2
    call    str_eq
    beqz    a0, .Lc_usage

    la      t1, ittyc_src_abs
    la      t3, ittyc_out_abs
.Lc_strip_cpy:
    bgeu    t1, t2, .Lc_strip_nul
    lbu     t4, 0(t1)
    sb      t4, 0(t3)
    addi    t1, t1, 1
    addi    t3, t3, 1
    j       .Lc_strip_cpy
.Lc_strip_nul:
    sb      zero, 0(t3)
    j       .Lc_open_disk

.Lc_explicit_out:
    la      a0, ittyc_cwd
    lw      a1, 8(s1)
    la      a2, ittyc_out_abs
    li      a3, PATH_BUF_SIZE
    call    path_resolve
    bltz    a0, .Lc_load_err

.Lc_open_disk:
    la      a0, ittyc_disk
    li      a1, DOS_USER_FS_SUPER_LBA
    call    oafs_disk_open
    bltz    a0, .Lc_load_err

    /* Compile source graph -> ITBC blob in ittyc_out_buf */
    la      a0, _ittyc_host_ops
    la      a1, ittyc_disk
    la      a2, ittyc_src_abs
    la      a3, ittyc_out_buf
    li      a4, ITTYC_OUT_CAP
    la      a5, ittyc_scratch_buf
    li      a6, ITTYC_SCRATCH_CAP
    call    itty_compile
    bnez    a1, .Lc_comp_err
    mv      s2, a0                  /* s2 = itbc_size */

    /* Load external /lib/itty/vm_stub.bin into freed ittyc_scratch_buf */
    la      a0, ittyc_disk
    la      a1, str_vm_stub_path
    la      a2, ittyc_scratch_buf
    li      a3, ITTYC_SCRATCH_CAP
    call    _ittyc_read_file
    li      t0, DOS_EXE_HEADER_SIZE
    blt     a0, t0, .Lc_stub_err
    addi    s3, a0, -DOS_EXE_HEADER_SIZE    /* s3 = stub_payload_sz */

    /* Validate OAEX magic and payload_sz == file_size - 32 */
    la      t0, ittyc_scratch_buf
    lw      t1, DOS_EXE_HEADER_OFF_MAGIC(t0)
    li      t2, DOS_EXE_HEADER_MAGIC
    bne     t1, t2, .Lc_stub_err
    lw      t1, DOS_EXE_HEADER_OFF_PAYLOAD_SZ(t0)
    bne     t1, s3, .Lc_stub_err

    /* Copy 32-byte OAEX header into ittyc_hdr_buf */
    la      t1, ittyc_hdr_buf
    li      t2, 0
.Lc_hdr_cpy:
    lw      t3, 0(t0)
    sw      t3, 0(t1)
    addi    t0, t0, 4
    addi    t1, t1, 4
    addi    t2, t2, 4
    li      t4, DOS_EXE_HEADER_SIZE
    bltu    t2, t4, .Lc_hdr_cpy

    /* Bundle any imported /lib/itty/<name>.imod files after vm_stub in scratch */
    mv      s0, s2                          /* s0 = padded_itbc_sz */
    li      s1, 0                           /* s1 = total_imods_sz */
    la      t0, ittyc_scratch_buf
    add     s4, t0, s3
    addi    s4, s4, DOS_EXE_HEADER_SIZE + 15
    andi    s4, s4, -16                     /* s4 = imods_buf_base (16B-aligned) */

    la      t0, ittyc_out_buf
    lw      s5, ITBC_HDR_OFF_NUM_EXT_MODS(t0)
    beqz    s5, .Lc_imods_done

    /* Zero-pad ITBC in ittyc_out_buf up to 16-byte alignment */
    addi    s0, s2, 15
    andi    s0, s0, -16
    li      t1, ITTYC_OUT_CAP
    bgtu    s0, t1, .Lc_imod_err
    add     t1, t0, s2
    add     t2, t0, s0
.Lc_pad_itbc:
    bgeu    t1, t2, .Lc_pad_done
    sb      zero, 0(t1)
    addi    t1, t1, 1
    j       .Lc_pad_itbc
.Lc_pad_done:

    /* Load each imported mod_id's .imod file consecutively at s4 */
    lw      t1, ITBC_HDR_OFF_EXT_MODS_OFF(t0)
    add     s6, t0, t1                      /* s6 = ext_mod_ids ptr */
    li      s7, 0                           /* s7 = loop index */
.Lc_imod_loop:
    bgeu    s7, s5, .Lc_imods_done
    add     t0, s6, s7
    lbu     t0, 0(t0)                       /* t0 = mod_id */
    beqz    t0, .Lc_imod_err
    li      t1, ITTY_MOD_RAND
    bgtu    t0, t1, .Lc_imod_err

    la      t1, _imod_path_tbl
    slli    t2, t0, 2
    add     t1, t1, t2
    lw      a1, 0(t1)                       /* path cstr */
    beqz    a1, .Lc_imod_err

    /* dst = s4 + s1; rem = (ittyc_scratch_buf + ITTYC_SCRATCH_CAP) - dst */
    add     a2, s4, s1
    la      t2, ittyc_scratch_buf
    li      t3, ITTYC_SCRATCH_CAP
    add     t2, t2, t3
    bgeu    a2, t2, .Lc_imod_err
    sub     a3, t2, a2
    la      a0, ittyc_disk
    call    _ittyc_read_file
    li      t0, IMOD_HDR_SIZE
    blt     a0, t0, .Lc_imod_err
    andi    t0, a0, 15
    bnez    t0, .Lc_imod_err

    /* Validate IMOD header magic, mod_id, and total_size == bytes_read */
    add     t1, s4, s1
    lw      t2, IMOD_HDR_OFF_MAGIC(t1)
    li      t3, IMOD_MAGIC
    bne     t2, t3, .Lc_imod_err
    lhu     t2, IMOD_HDR_OFF_MOD_ID(t1)
    add     t3, s6, s7
    lbu     t3, 0(t3)
    bne     t2, t3, .Lc_imod_err
    lw      t2, IMOD_HDR_OFF_TOTAL_SIZE(t1)
    bne     t2, a0, .Lc_imod_err

    add     s1, s1, a0
    addi    s7, s7, 1
    j       .Lc_imod_loop

.Lc_imods_done:
    /* Compute chained IEEE 802.3 CRC-32 over stub_payload + padded_itbc + imods */
    li      a0, -1                          /* init crc = 0xFFFFFFFF */
    la      a1, ittyc_scratch_buf
    addi    a1, a1, DOS_EXE_HEADER_SIZE
    mv      a2, s3
    call    _crc32_update

    la      a1, ittyc_out_buf
    mv      a2, s0
    call    _crc32_update

    beqz    s1, .Lc_crc_fin
    mv      a1, s4
    mv      a2, s1
    call    _crc32_update
.Lc_crc_fin:
    xori    t4, a0, -1                      /* final crc32 */

    /* Patch payload_sz and crc32 in ittyc_hdr_buf */
    la      t0, ittyc_hdr_buf
    add     t1, s3, s0
    add     t1, t1, s1                      /* new_payload_sz */
    sw      t1, DOS_EXE_HEADER_OFF_PAYLOAD_SZ(t0)
    sw      t4, DOS_EXE_HEADER_OFF_CRC32(t0)

    /* Open/create output file on OasisFS & write header + stub + ITBC + imods */
    la      a0, ittyc_out_abs
    call    _ittyc_open_output
    bltz    a0, .Lc_write_err

    la      a0, ittyc_hdr_buf
    li      a1, DOS_EXE_HEADER_SIZE
    call    _ittyc_write_all
    bltz    a0, .Lc_write_err

    la      a0, ittyc_scratch_buf
    addi    a0, a0, DOS_EXE_HEADER_SIZE
    mv      a1, s3
    call    _ittyc_write_all
    bltz    a0, .Lc_write_err

    la      a0, ittyc_out_buf
    mv      a1, s0
    call    _ittyc_write_all
    bltz    a0, .Lc_write_err

    beqz    s1, .Lc_print_ok
    mv      a0, s4
    mv      a1, s1
    call    _ittyc_write_all
    bltz    a0, .Lc_write_err

.Lc_print_ok:
    /* Print success summary */
    la      a0, str_ok_pfx
    li      a7, DOS_CONSOLE_PUTS
    ecall
    la      a0, ittyc_out_abs
    li      a7, DOS_CONSOLE_PUTS
    ecall
    la      a0, str_ok_mid
    li      a7, DOS_CONSOLE_PUTS
    ecall
    add     a0, s3, s0
    add     a0, a0, s1
    addi    a0, a0, DOS_EXE_HEADER_SIZE
    la      a1, ittyc_dec_buf
    li      a2, 16
    call    str_u32_to_dec
    la      a0, ittyc_dec_buf
    li      a7, DOS_CONSOLE_PUTS
    ecall
    la      a0, str_ok_end
    li      a7, DOS_CONSOLE_PUTS
    ecall
    li      a0, 0
    j       .Lc_ret

.Lc_usage:
    la      a0, str_usage
    li      a7, DOS_CONSOLE_PUTS
    ecall
    li      a0, ITTY_ERR_LOAD
    j       .Lc_ret

.Lc_load_err:
    la      a0, str_load_err
    li      a7, DOS_CONSOLE_PUTS
    ecall
    li      a0, ITTY_ERR_LOAD
    j       .Lc_ret

.Lc_stub_err:
    la      a0, str_stub_err
    li      a7, DOS_CONSOLE_PUTS
    ecall
    li      a0, ITTY_ERR_LOAD
    j       .Lc_ret

.Lc_imod_err:
    la      a0, str_imod_err
    li      a7, DOS_CONSOLE_PUTS
    ecall
    li      a0, ITTY_ERR_LOAD
    j       .Lc_ret

.Lc_write_err:
    la      a0, str_write_err
    li      a7, DOS_CONSOLE_PUTS
    ecall
    li      a0, ITTY_ERR_LOAD
    j       .Lc_ret

.Lc_comp_err:
    mv      s2, a1                  /* save error code 1..8 */
    /* Best-effort flush captured error text to /tmp/error */
    la      t0, ittyc_crash_len
    lw      t1, 0(t0)
    beqz    t1, .Lc_comp_err_ret
    call    _ittyc_write_crash_file
.Lc_comp_err_ret:
    mv      a0, s2

.Lc_ret:
    lw      s7, 12(sp)
    lw      s6, 16(sp)
    lw      s5, 20(sp)
    lw      s4, 24(sp)
    lw      s3, 28(sp)
    lw      s2, 32(sp)
    lw      s1, 36(sp)
    lw      s0, 40(sp)
    lw      ra, 44(sp)
    addi    sp, sp, 48
    ret
.size _start, . - _start


/* ----------------------------------------------------------------------------
 * _crc32_update(a0 = crc, a1 = data_ptr, a2 = len) -> a0 = updated crc
 * ---------------------------------------------------------------------------- */
.section .text._crc32_update, "ax", @progbits
.type   _crc32_update, @function
_crc32_update:
    li      t0, 0xEDB88320
    add     t1, a1, a2
.Lcrc_byte:
    bgeu    a1, t1, .Lcrc_done
    lbu     t2, 0(a1)
    xor     a0, a0, t2
    li      t3, 8
.Lcrc_bit:
    andi    t4, a0, 1
    srli    a0, a0, 1
    beqz    t4, .Lcrc_next_bit
    xor     a0, a0, t0
.Lcrc_next_bit:
    addi    t3, t3, -1
    bnez    t3, .Lcrc_bit
    addi    a1, a1, 1
    j       .Lcrc_byte
.Lcrc_done:
    ret
.size _crc32_update, . - _crc32_update


/* ----------------------------------------------------------------------------
 * _ittyc_read_file(a0 = oafs_disk, a1 = abs_path, a2 = dst_buf, a3 = max_bytes)
 *   -> a0 = bytes_read (>= 0), -1 (ERR_LOAD), or -2 (ERR_RESOURCE)
 * ---------------------------------------------------------------------------- */
.section .text._ittyc_read_file, "ax", @progbits
.type   _ittyc_read_file, @function
_ittyc_read_file:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)

    mv      s0, a0                  /* disk */
    mv      s1, a1                  /* path cursor */
    mv      s2, a2                  /* dst_buf */
    mv      s3, a3                  /* max_bytes */

    la      a1, ittyc_dir
    call    oafs_file_open_root
    bltz    a0, .Lirf_err

.Lirf_walk:
    beqz    s1, .Lirf_read
    mv      a0, s1
    la      a1, ittyc_comp_buf
    li      a2, PATH_COMPONENT_BUF_SIZE
    call    path_next_component
    bltz    a0, .Lirf_err
    beqz    a1, .Lirf_read
    mv      s1, a0

    la      a0, ittyc_dir
    la      a1, ittyc_file
    la      a2, ittyc_comp_buf
    call    oafs_dir_open
    bltz    a0, .Lirf_err

    la      t0, ittyc_file
    la      t1, ittyc_dir
    lw      t2,  0(t0); sw t2,  0(t1)
    lw      t2,  4(t0); sw t2,  4(t1)
    lw      t2,  8(t0); sw t2,  8(t1)
    lw      t2, 12(t0); sw t2, 12(t1)
    j       .Lirf_walk

.Lirf_read:
    la      a0, ittyc_dir
    call    oafs_file_stat
    bltz    a0, .Lirf_err
    bgtu    a1, s3, .Lirf_big
    mv      s3, a1                  /* total_len to return */
    mv      s1, a1                  /* remaining bytes */
.Lirf_chunk:
    beqz    s1, .Lirf_done
    li      a7, DOS_SYS_YIELD
    ecall
    li      a2, ITTYC_IO_CHUNK
    bleu    a2, s1, 1f
    mv      a2, s1
1:
    la      a0, ittyc_dir
    mv      a1, s2
    call    oafs_file_read
    blez    a0, .Lirf_err
    add     s2, s2, a0
    sub     s1, s1, a0
    j       .Lirf_chunk
.Lirf_done:
    mv      a0, s3
    j       .Lirf_ret

.Lirf_big:
    li      a0, -2
    j       .Lirf_ret
.Lirf_err:
    li      a0, -1
.Lirf_ret:
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _ittyc_read_file, . - _ittyc_read_file


/* ----------------------------------------------------------------------------
 * _ittyc_write_all(a0 = src_buf, a1 = len) -> a0 = 0 on ok, < 0 on error
 *   Writes `len` bytes to `ittyc_file` in ITTYC_IO_CHUNK chunks, yielding to
 *   DOS between chunks so the busy spinner and scrollback stay responsive.
 * ---------------------------------------------------------------------------- */
.section .text._ittyc_write_all, "ax", @progbits
.type   _ittyc_write_all, @function
_ittyc_write_all:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    mv      s0, a0                  /* src cursor */
    mv      s1, a1                  /* remaining bytes */
.Liwa_loop:
    beqz    s1, .Liwa_ok
    li      a7, DOS_SYS_YIELD
    ecall
    li      a2, ITTYC_IO_CHUNK
    bleu    a2, s1, 1f
    mv      a2, s1
1:
    la      a0, ittyc_file
    mv      a1, s0
    call    oafs_file_write
    blez    a0, .Liwa_err
    add     s0, s0, a0
    sub     s1, s1, a0
    j       .Liwa_loop
.Liwa_ok:
    li      a0, 0
    j       .Liwa_ret
.Liwa_err:
    li      a0, -1
.Liwa_ret:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _ittyc_write_all, . - _ittyc_write_all


/* ----------------------------------------------------------------------------
 * _ittyc_open_output(a0 = out_abs_path) -> a0 = 0 on ok, < 0 on error
 *   Opens parent directory, then opens+truncates existing file or creates new
 *   file in `ittyc_file`.
 * ---------------------------------------------------------------------------- */
.section .text._ittyc_open_output, "ax", @progbits
.type   _ittyc_open_output, @function
_ittyc_open_output:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)

    /* Split out_abs_path into parent dir (ittyc_out_dir) and basename (s1) */
    mv      t0, a0
    mv      t1, a0                  /* last_slash */
    li      t2, PATH_SEP
.Loo_scan:
    lbu     t3, 0(t0)
    beqz    t3, .Loo_split
    bne     t3, t2, .Loo_snext
    mv      t1, t0
.Loo_snext:
    addi    t0, t0, 1
    j       .Loo_scan

.Loo_split:
    addi    s1, t1, 1               /* basename */
    lbu     t3, 0(s1)
    beqz    t3, .Loo_err            /* cannot overwrite "/" */

    la      t4, ittyc_out_dir
    bne     t1, a0, .Loo_dcpy
    sb      t2, 0(t4)
    sb      zero, 1(t4)
    j       .Loo_walk_init
.Loo_dcpy:
    bgeu    a0, t1, .Loo_dnul
    lbu     t3, 0(a0)
    sb      t3, 0(t4)
    addi    a0, a0, 1
    addi    t4, t4, 1
    j       .Loo_dcpy
.Loo_dnul:
    sb      zero, 0(t4)

.Loo_walk_init:
    la      a0, ittyc_disk
    la      a1, ittyc_dir
    call    oafs_file_open_root
    bltz    a0, .Loo_err

    la      s0, ittyc_out_dir
.Loo_walk:
    beqz    s0, .Loo_open_file
    mv      a0, s0
    la      a1, ittyc_comp_buf
    li      a2, PATH_COMPONENT_BUF_SIZE
    call    path_next_component
    bltz    a0, .Loo_err
    beqz    a1, .Loo_open_file
    mv      s0, a0

    la      a0, ittyc_dir
    la      a1, ittyc_file
    la      a2, ittyc_comp_buf
    call    oafs_dir_open
    bltz    a0, .Loo_err
    andi    t0, a1, OAFS_FLAG_DIR
    beqz    t0, .Loo_err

    la      t0, ittyc_file
    la      t1, ittyc_dir
    lw      t2,  0(t0); sw t2,  0(t1)
    lw      t2,  4(t0); sw t2,  4(t1)
    lw      t2,  8(t0); sw t2,  8(t1)
    lw      t2, 12(t0); sw t2, 12(t1)
    j       .Loo_walk

.Loo_open_file:
    /* Try opening existing file first */
    la      a0, ittyc_dir
    la      a1, ittyc_file
    mv      a2, s1
    call    oafs_dir_open
    bltz    a0, .Loo_create

    /* Exists: ensure not a directory, then truncate to 0 */
    andi    t0, a1, OAFS_FLAG_DIR
    bnez    t0, .Loo_err
    la      a0, ittyc_file
    call    oafs_file_truncate
    j       .Loo_ret

.Loo_create:
    li      t0, OAFS_ERR_NOT_FOUND
    bne     a0, t0, .Loo_err
    la      a0, ittyc_dir
    la      a1, ittyc_file
    mv      a2, s1
    li      a3, 0                   /* regular file */
    li      a4, OAFS_TYPE_BIN
    call    oafs_dir_create
    j       .Loo_ret

.Loo_err:
    li      a0, -1
.Loo_ret:
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _ittyc_open_output, . - _ittyc_open_output

/* ----------------------------------------------------------------------------
 * _ittyc_write_error(a0 = host_ctx, a1 = cstr)
 *   Tees compile error text to DOS_CONSOLE_PUTS and ittyc_crash_buf.
 * ---------------------------------------------------------------------------- */
.section .text._ittyc_write_error, "ax", @progbits
.type   _ittyc_write_error, @function
_ittyc_write_error:
    la      t5, ittyc_crash_len
    lw      t0, 0(t5)
    li      t1, 512
    la      t2, ittyc_crash_buf
    add     t2, t2, t0
    mv      t3, a1
.Liwe_cpy:
    bgeu    t0, t1, .Liwe_puts
    lbu     t4, 0(t3)
    beqz    t4, .Liwe_puts
    sb      t4, 0(t2)
    addi    t0, t0, 1
    addi    t2, t2, 1
    addi    t3, t3, 1
    j       .Liwe_cpy
.Liwe_puts:
    sw      t0, 0(t5)
    mv      a0, a1
    li      a7, DOS_CONSOLE_PUTS
    ecall
    ret
.size _ittyc_write_error, . - _ittyc_write_error


/* ----------------------------------------------------------------------------
 * _ittyc_write_crash_file() — best-effort creates /tmp & writes /tmp/error
 * ---------------------------------------------------------------------------- */
.section .text._ittyc_write_crash_file, "ax", @progbits
.type   _ittyc_write_crash_file, @function
_ittyc_write_crash_file:
    addi    sp, sp, -16
    sw      ra, 12(sp)

    la      a0, ittyc_disk
    la      a1, ittyc_dir
    call    oafs_file_open_root
    bltz    a0, .Liwcf_ret

    la      a0, ittyc_dir
    la      a1, ittyc_file
    la      a2, str_tmp_dir
    call    oafs_dir_open
    bgez    a0, .Liwcf_chk_tmp
    li      t0, OAFS_ERR_NOT_FOUND
    bne     a0, t0, .Liwcf_ret
    la      a0, ittyc_dir
    la      a1, ittyc_file
    la      a2, str_tmp_dir
    li      a3, OAFS_FLAG_DIR
    li      a4, OAFS_TYPE_NONE
    call    oafs_dir_create
    bltz    a0, .Liwcf_ret
    j       .Liwcf_tmp_ok

.Liwcf_chk_tmp:
    andi    t0, a1, OAFS_FLAG_DIR
    beqz    t0, .Liwcf_ret

.Liwcf_tmp_ok:
    la      t0, ittyc_file
    la      t1, ittyc_dir
    lw      t2,  0(t0); sw t2,  0(t1)
    lw      t2,  4(t0); sw t2,  4(t1)
    lw      t2,  8(t0); sw t2,  8(t1)
    lw      t2, 12(t0); sw t2, 12(t1)

    la      a0, ittyc_dir
    la      a1, ittyc_file
    la      a2, str_crash_name
    call    oafs_dir_open
    bltz    a0, .Liwcf_create
    andi    t0, a1, OAFS_FLAG_DIR
    bnez    t0, .Liwcf_ret
    la      a0, ittyc_file
    call    oafs_file_truncate
    bltz    a0, .Liwcf_ret
    j       .Liwcf_write

.Liwcf_create:
    li      t0, OAFS_ERR_NOT_FOUND
    bne     a0, t0, .Liwcf_ret
    la      a0, ittyc_dir
    la      a1, ittyc_file
    la      a2, str_crash_name
    li      a3, 0
    li      a4, OAFS_TYPE_TEXT
    call    oafs_dir_create
    bltz    a0, .Liwcf_ret

.Liwcf_write:
    la      a0, ittyc_file
    la      a1, ittyc_crash_buf
    la      t0, ittyc_crash_len
    lw      a2, 0(t0)
    call    oafs_file_write

.Liwcf_ret:
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _ittyc_write_crash_file, . - _ittyc_write_crash_file


.section .rodata.ittyc_str, "a", @progbits
str_dot_ity:    .asciz ".ity"
str_usage:      .asciz "ERROR: usage: ittyc <src.ity> [output_exe]\n"
str_load_err:     .asciz "ERROR: cannot open source file or disk\n"
str_stub_err:     .asciz "ERROR: cannot load /lib/itty/vm_stub.bin\n"
str_imod_err:     .asciz "ERROR: cannot load required .imod module from /lib/itty/\n"
str_write_err:    .asciz "ERROR: cannot write output executable\n"
str_vm_stub_path: .asciz "/lib/itty/vm_stub.bin"
str_imod_time:    .asciz "/lib/itty/time.imod"
str_imod_file:    .asciz "/lib/itty/file.imod"
str_imod_dos:     .asciz "/lib/itty/dos.imod"
str_imod_video:   .asciz "/lib/itty/video.imod"
str_imod_input:   .asciz "/lib/itty/input.imod"
str_imod_misc:    .asciz "/lib/itty/misc.imod"
str_imod_draw:    .asciz "/lib/itty/draw.imod"
str_imod_rand:    .asciz "/lib/itty/rand.imod"
.balign 4
_imod_path_tbl:
    .word   0
    .word   str_imod_time           /* ITTY_MOD_TIME (1) */
    .word   str_imod_file           /* ITTY_MOD_FILE (2) */
    .word   str_imod_dos            /* ITTY_MOD_DOS (3) */
    .word   str_imod_video          /* ITTY_MOD_VIDEO (4) */
    .word   str_imod_input          /* ITTY_MOD_INPUT (5) */
    .word   str_imod_misc           /* ITTY_MOD_MISC (6) */
    .word   str_imod_draw           /* ITTY_MOD_DRAW (7) */
    .word   str_imod_rand           /* ITTY_MOD_RAND (8) */
str_tmp_dir:    .asciz "tmp"
str_crash_name: .asciz "error"
str_ok_pfx:     .asciz "Compiled "
str_ok_mid:     .asciz " ("
str_ok_end:     .asciz " bytes)\n"
