/*
 * ============================================================================
 * Itty Conformance Test Runner (`itty_conformance.S`)
 * ============================================================================
 * Loads `itty_tests.txt` from OasisFS (user volume, DOS_USER_FS_SUPER_LBA)
 * and runs every `@TEST` block in-memory via `itty_compile` -> `itty_vm_run`,
 * checking exact exit code and exact raw stdout bytes (including embedded NUL).
 *
 * Reference: ../itty_test.py, ../itty_tests.txt
 * ============================================================================
 */

#include "dos_abi.h"
#include "oafs.h"
#include "path.h"
#include "glob.h"
#include "itty_vm.h"
#include "test_harness.h"

#define CONF_FILE_BUF_CAP       32768   /* 32 KB per .ittytest file */
#define CONF_MAX_FILES          16
#define CONF_FILES_DATA_CAP     8192
#define CONF_MAX_ARGS           16
#define CONF_OUT_CAP            4096

.section .bss.itty_conformance, "aw", @nobits
.balign 16
conf_oafs_disk:     .space  OAFS_DISK_SIZE
conf_oafs_file:     .space  OAFS_FILE_SIZE
conf_glob_ctx:      .space  GLOB_CTX_SIZE
conf_cwd_buf:       .space  PATH_BUF_SIZE
conf_abs_path:      .space  PATH_BUF_SIZE

conf_test_buf:      .space  CONF_FILE_BUF_CAP
conf_test_name:     .space  64
conf_args_buf:      .space  256
conf_argv:          .space  (CONF_MAX_ARGS * 4)
conf_argc:          .space  4

/* Per-test in-RAM VFS table: { path_ptr, data_ptr, data_len } * (16 + 1) */
conf_files:         .space  ((CONF_MAX_FILES + 1) * 12)
conf_file_paths:    .space  (CONF_MAX_FILES * PATH_BUF_SIZE)
conf_files_data:    .space  CONF_FILES_DATA_CAP
conf_num_files:     .space  4
conf_files_dlen:    .space  4

conf_exp_out:       .space  CONF_OUT_CAP
conf_exp_out_len:   .space  4
conf_act_out:       .space  CONF_OUT_CAP
conf_act_out_len:   .space  4
conf_exp_rc:        .space  4
conf_passed:        .space  4
conf_failed:        .space  4
conf_dec_buf:       .space  16

.section .rodata.itty_conformance, "a", @progbits
.balign 4
conf_host_ops:
    .word   _conf_read_file
    .word   _conf_write_stdout
    .word   0
    .word   _conf_yield
    .word   0                       /* call_ext (dispatched via VmModTable) */

_conf_str_lib:      .asciz "lib"
_conf_str_itty:     .asciz "itty"
_conf_imod_time:    .asciz "time.imod"
_conf_imod_file:    .asciz "file.imod"
_conf_imod_dos:     .asciz "dos.imod"
_conf_imod_video:   .asciz "video.imod"
_conf_imod_input:   .asciz "input.imod"
_conf_imod_misc:    .asciz "misc.imod"
_conf_imod_draw:    .asciz "draw.imod"
_conf_imod_rand:    .asciz "rand.imod"
.balign 4
_conf_imod_names:
    .word   0
    .word   _conf_imod_time
    .word   _conf_imod_file
    .word   _conf_imod_dos
    .word   _conf_imod_video
    .word   _conf_imod_input
    .word   _conf_imod_misc
    .word   _conf_imod_draw
    .word   _conf_imod_rand

.section .text.itty_conformance, "ax", @progbits

/* ----------------------------------------------------------------------------
 * Mock VFS & Host Callbacks
 * ---------------------------------------------------------------------------- */
.type   _conf_read_file, @function
_conf_read_file:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    mv      s0, a0                  /* conf_files table */
    mv      s1, a1                  /* target abs_path */
    mv      s2, a2                  /* dst */
    mv      s3, a3                  /* max */
.Lcrf_loop:
    lw      a0, 0(s0)
    beqz    a0, .Lcrf_nf
    mv      a1, s1
    call    str_eq
    bnez    a0, .Lcrf_hit
    addi    s0, s0, 12
    j       .Lcrf_loop
.Lcrf_hit:
    lw      t0, 4(s0)               /* data_ptr */
    lw      t1, 8(s0)               /* data_len */
    bgtu    t1, s3, .Lcrf_big
    mv      t2, s2
    add     t3, t0, t1
.Lcrf_cpy:
    bgeu    t0, t3, .Lcrf_ok
    lbu     t4, 0(t0)
    sb      t4, 0(t2)
    addi    t0, t0, 1
    addi    t2, t2, 1
    j       .Lcrf_cpy
.Lcrf_ok:
    mv      a0, t1
    j       .Lcrf_ret
.Lcrf_big:
    li      a0, -2
    j       .Lcrf_ret
.Lcrf_nf:
    li      a0, -1
.Lcrf_ret:
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _conf_read_file, . - _conf_read_file

.type   _conf_write_stdout, @function
_conf_write_stdout:
    la      t0, conf_act_out_len
    lw      t1, 0(t0)
    la      t2, conf_act_out
    add     t2, t2, t1
    add     t3, a1, a2
    li      t4, CONF_OUT_CAP
.Lcws_loop:
    bgeu    a1, t3, .Lcws_done
    bgeu    t1, t4, .Lcws_done
    lbu     t5, 0(a1)
    sb      t5, 0(t2)
    addi    a1, a1, 1
    addi    t2, t2, 1
    addi    t1, t1, 1
    j       .Lcws_loop
.Lcws_done:
    sw      t1, 0(t0)
    ret
.size _conf_write_stdout, . - _conf_write_stdout

.type   _conf_yield, @function
_conf_yield:
    li      a7, DOS_SYS_YIELD
    ecall
    ret
.size _conf_yield, . - _conf_yield


/* ----------------------------------------------------------------------------
 * _oafs_read_file_lba(a0 = head_lba, a1 = dst_buf, a2 = max_bytes)
 *   -> a0 = bytes_read (>= 0) or < 0 on error
 *   Uses already-opened `conf_oafs_disk`.
 * ---------------------------------------------------------------------------- */
.type   _oafs_read_file_lba, @function
_oafs_read_file_lba:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    mv      s0, a1                  /* dst_buf */
    mv      s1, a2                  /* max_bytes */

    mv      a2, a0                  /* head_lba */
    la      a0, conf_oafs_disk
    la      a1, conf_oafs_file
    call    oafs_file_open_lba
    bltz    a0, .Lorf_ret

    la      a0, conf_oafs_file
    call    oafs_file_stat
    bltz    a0, .Lorf_ret
    bgtu    a1, s1, .Lorf_too_big
    mv      a2, a1                  /* size_bytes */
    la      a0, conf_oafs_file
    mv      a1, s0
    call    oafs_file_read
    j       .Lorf_ret

.Lorf_too_big:
    li      a0, -2
.Lorf_ret:
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _oafs_read_file_lba, . - _oafs_read_file_lba


/* ----------------------------------------------------------------------------
 * _conf_bundle_imods(a0 = itbc_src, a1 = dst_buf, a2 = dst_cap)
 *   -> (a0 = ram_base, a1 = err, a2 = used_file)
 *   Copies ITBC to `dst_buf`, aligns to 16 B, and loads any required
 *   `/lib/itty/<name>.imod` files from `conf_oafs_disk` right after it.
 * ---------------------------------------------------------------------------- */
.type   _conf_bundle_imods, @function
_conf_bundle_imods:
    addi    sp, sp, -80
    sw      ra, 76(sp)
    sw      s0, 72(sp)
    sw      s1, 68(sp)
    sw      s2, 64(sp)
    sw      s3, 60(sp)
    sw      s4, 56(sp)
    sw      s5, 52(sp)
    sw      s6, 48(sp)
    sw      s7, 44(sp)
    /* 0(sp)..15(sp) = lib_dir (16B), 16(sp)..31(sp) = itty_dir (16B) */

    mv      s0, a0                  /* itbc_src */
    mv      s1, a1                  /* dst_buf */
    add     s2, a1, a2              /* dst_end */
    li      s7, 0                   /* used_file = 0 */

    /* Copy ITBC (4B-aligned total_size) to dst_buf */
    lw      t0, ITBC_HDR_OFF_TOTAL_SIZE(s0)
    addi    t1, t0, 15
    andi    t1, t1, -16             /* aligned_itbc_sz */
    add     s3, s1, t1              /* s3 = cur (first imod / ram_base) */
    bgtu    s3, s2, .Lcbi_err

    mv      t2, s0
    mv      t3, s1
    add     t4, s0, t0
.Lcbi_cpy:
    bgeu    t2, t4, .Lcbi_pad
    lw      t5, 0(t2)
    sw      t5, 0(t3)
    addi    t2, t2, 4
    addi    t3, t3, 4
    j       .Lcbi_cpy
.Lcbi_pad:
    bgeu    t3, s3, .Lcbi_chk
    sw      zero, 0(t3)
    addi    t3, t3, 4
    j       .Lcbi_pad

.Lcbi_chk:
    lw      s4, ITBC_HDR_OFF_NUM_EXT_MODS(s1)
    beqz    s4, .Lcbi_ok

    /* Open /lib/itty on conf_oafs_disk */
    la      a0, conf_oafs_disk
    mv      a1, sp                  /* root_dir -> 0(sp) */
    call    oafs_file_open_root
    bltz    a0, .Lcbi_err
    mv      a0, sp
    addi    a1, sp, 16              /* lib_dir -> 16(sp) */
    la      a2, _conf_str_lib
    call    oafs_dir_open
    bltz    a0, .Lcbi_err
    addi    a0, sp, 16
    mv      a1, sp                  /* itty_dir -> 0(sp) */
    la      a2, _conf_str_itty
    call    oafs_dir_open
    bltz    a0, .Lcbi_err

    lw      t0, ITBC_HDR_OFF_EXT_MODS_OFF(s1)
    add     s5, s1, t0              /* ext_mod_ids ptr */
    li      s6, 0                   /* i */
.Lcbi_loop:
    bgeu    s6, s4, .Lcbi_ok
    add     t0, s5, s6
    lbu     t0, 0(t0)               /* mod_id */
    li      t1, ITTY_MOD_FILE
    bne     t0, t1, .Lcbi_not_file
    li      s7, 1
.Lcbi_not_file:
    beqz    t0, .Lcbi_err
    li      t1, ITTY_MOD_RAND
    bgtu    t0, t1, .Lcbi_err

    la      t1, _conf_imod_names
    slli    t2, t0, 2
    add     t1, t1, t2
    lw      a2, 0(t1)               /* "<name>.imod" */
    mv      a0, sp                  /* itty_dir */
    la      a1, conf_oafs_file
    call    oafs_dir_open
    bltz    a0, .Lcbi_err

    la      a0, conf_oafs_file
    call    oafs_file_stat
    bltz    a0, .Lcbi_err
    sub     t0, s2, s3              /* remaining space */
    bgtu    a1, t0, .Lcbi_err
    mv      a2, a1                  /* size */
    la      a0, conf_oafs_file
    mv      a1, s3
    call    oafs_file_read
    bltz    a0, .Lcbi_err
    add     s3, s3, a0
    addi    s6, s6, 1
    j       .Lcbi_loop

.Lcbi_ok:
    mv      a0, s3                  /* ram_base */
    li      a1, ITTY_ERR_OK
    mv      a2, s7                  /* used_file */
    j       .Lcbi_ret
.Lcbi_err:
    li      a0, 0
    li      a1, ITTY_ERR_LOAD
    li      a2, 0
.Lcbi_ret:
    lw      s7, 44(sp)
    lw      s6, 48(sp)
    lw      s5, 52(sp)
    lw      s4, 56(sp)
    lw      s3, 60(sp)
    lw      s2, 64(sp)
    lw      s1, 68(sp)
    lw      s0, 72(sp)
    lw      ra, 76(sp)
    addi    sp, sp, 80
    ret
.size _conf_bundle_imods, . - _conf_bundle_imods


/* ----------------------------------------------------------------------------
 * Line Parsing Helpers
 * ---------------------------------------------------------------------------- */

/* _starts_with(a0 = line, a1 = line_len, a2 = prefix_cstr) -> a0 = 1 or 0 */
.type   _starts_with, @function
_starts_with:
    li      t0, 0
.Lsw_loop:
    lbu     t1, 0(a2)
    beqz    t1, .Lsw_yes
    bgeu    t0, a1, .Lsw_no
    lbu     t2, 0(a0)
    bne     t1, t2, .Lsw_no
    addi    a0, a0, 1
    addi    a2, a2, 1
    addi    t0, t0, 1
    j       .Lsw_loop
.Lsw_yes:
    li      a0, 1
    ret
.Lsw_no:
    li      a0, 0
    ret
.size _starts_with, . - _starts_with

/* _next_line(a0 = cur, a1 = end) -> (a0 = next_cur, a1 = stripped_len, a2 = has_lf)
 *   Original line starts at old `a0`; `stripped_len` excludes trailing \r\n or \n.
 */
.type   _next_line, @function
_next_line:
    mv      t0, a0                  /* start */
    mv      t1, a0                  /* scan */
    li      a2, 0                   /* has_lf */
.Lnl_scan:
    bgeu    t1, a1, .Lnl_eof
    lbu     t2, 0(t1)
    li      t3, 0x0A
    beq     t2, t3, .Lnl_lf
    addi    t1, t1, 1
    j       .Lnl_scan
.Lnl_lf:
    li      a2, 1
    addi    a0, t1, 1               /* next_cur = after \n */
    j       .Lnl_strip_cr
.Lnl_eof:
    mv      a0, t1
.Lnl_strip_cr:
    sub     a1, t1, t0              /* len without \n */
    beqz    a1, .Lnl_ret
    addi    t2, t1, -1
    lbu     t3, 0(t2)
    li      t4, 0x0D
    bne     t3, t4, .Lnl_ret
    addi    a1, a1, -1              /* strip \r */
.Lnl_ret:
    ret
.size _next_line, . - _next_line

/* _parse_rc(a0 = ptr, a1 = len) -> a0 = rc_int */
.type   _parse_rc, @function
_parse_rc:
    /* Trim leading spaces */
.Lprc_trim:
    beqz    a1, .Lprc_zero
    lbu     t0, 0(a0)
    li      t1, ' '
    bne     t0, t1, .Lprc_chk
    addi    a0, a0, 1
    addi    a1, a1, -1
    j       .Lprc_trim

.Lprc_chk:
    /* Check if starts with 'E' (ERR_*) */
    li      t1, 'E'
    bne     t0, t1, .Lprc_dec

    /* Match ERR_LOAD..ERR_RESOURCE by 5th char (index 4: L/L/S/N/T/C/D/R) + 6th */
    li      t2, 7
    bltu    a1, t2, .Lprc_zero
    lbu     t0, 4(a0)
    lbu     t1, 5(a0)
    li      t2, 'L'
    bne     t0, t2, .Lprc_s
    li      t2, 'O'
    beq     t1, t2, .Lprc_1         /* ERR_LOAD */
    li      a0, ITTY_ERR_LEX        /* ERR_LEX */
    ret
.Lprc_1:
    li      a0, ITTY_ERR_LOAD
    ret
.Lprc_s:
    li      t2, 'S'
    bne     t0, t2, .Lprc_n
    li      a0, ITTY_ERR_SYNTAX
    ret
.Lprc_n:
    li      t2, 'N'
    bne     t0, t2, .Lprc_t
    li      a0, ITTY_ERR_NAME
    ret
.Lprc_t:
    li      t2, 'T'
    bne     t0, t2, .Lprc_c
    li      a0, ITTY_ERR_TYPE
    ret
.Lprc_c:
    li      t2, 'C'
    bne     t0, t2, .Lprc_d
    li      a0, ITTY_ERR_CALL
    ret
.Lprc_d:
    li      t2, 'D'
    bne     t0, t2, .Lprc_f
    li      a0, ITTY_ERR_DOMAIN
    ret
.Lprc_f:
    li      t2, 'F'
    bne     t0, t2, .Lprc_r
    li      a0, ITTY_ERR_FAIL
    ret
.Lprc_r:
    li      a0, ITTY_ERR_RESOURCE
    ret

.Lprc_dec:
    li      t0, 0
    li      t3, 10
.Lprc_dloop:
    beqz    a1, .Lprc_ddone
    lbu     t1, 0(a0)
    addi    t1, t1, -'0'
    bgeu    t1, t3, .Lprc_ddone
    mul     t0, t0, t3
    add     t0, t0, t1
    addi    a0, a0, 1
    addi    a1, a1, -1
    j       .Lprc_dloop
.Lprc_ddone:
    mv      a0, t0
    ret
.Lprc_zero:
    li      a0, 0
    ret
.size _parse_rc, . - _parse_rc

/* _add_or_select_file(a0 = rel_ptr, a1 = rel_len) -> a0 = file_idx */
.type   _add_or_select_file, @function
_add_or_select_file:
    addi    sp, sp, -288            /* 256B tmp_rel at 0(sp) + 32B regs */
    sw      ra, 284(sp)
    sw      s0, 280(sp)
    sw      s1, 276(sp)

    /* Copy rel_path + NUL into 0(sp) */
    li      t0, 255
    bleu    a1, t0, 1f
    mv      a1, t0
1:
    mv      t0, sp
    add     t1, a0, a1
.Laosf_cpy:
    bgeu    a0, t1, .Laosf_nul
    lbu     t2, 0(a0)
    sb      t2, 0(t0)
    addi    a0, a0, 1
    addi    t0, t0, 1
    j       .Laosf_cpy
.Laosf_nul:
    sb      zero, 0(t0)

    la      t0, conf_num_files
    lw      s0, 0(t0)               /* idx */
    li      t1, CONF_MAX_FILES
    bgeu    s0, t1, .Laosf_cap

    /* Resolve against "/" into conf_file_paths[idx] */
    la      s1, conf_file_paths
    slli    t1, s0, 8               /* * 256 */
    add     s1, s1, t1
    la      a0, _str_root_slash
    mv      a1, sp
    mv      a2, s1
    li      a3, PATH_BUF_SIZE
    call    path_resolve

    /* Record conf_files[idx] */
    la      t0, conf_files
    li      t1, 12
    mul     t1, s0, t1
    add     t0, t0, t1
    sw      s1, 0(t0)               /* path_ptr */
    la      t2, conf_files_data
    la      t3, conf_files_dlen
    lw      t3, 0(t3)
    add     t2, t2, t3
    sw      t2, 4(t0)               /* data_ptr */
    sw      zero, 8(t0)             /* data_len = 0 */
    sw      zero, 12(t0)            /* sentinel next entry = 0 */

    /* If first file, set conf_argv[0] = path_ptr */
    bnez    s0, .Laosf_inc
    la      t2, conf_argv
    sw      s1, 0(t2)
.Laosf_inc:
    addi    t2, s0, 1
    la      t3, conf_num_files
    sw      t2, 0(t3)
    mv      a0, s0
    j       .Laosf_ret

.Laosf_cap:
    li      a0, 0
.Laosf_ret:
    lw      s1, 276(sp)
    lw      s0, 280(sp)
    lw      ra, 284(sp)
    addi    sp, sp, 288
    ret
.size _add_or_select_file, . - _add_or_select_file


/* ----------------------------------------------------------------------------
 * _run_one_conformance_test()
 *   Compiles & runs the parsed test in `conf_*` globals, updates pass/fail.
 * ---------------------------------------------------------------------------- */
.type   _run_one_conformance_test, @function
_run_one_conformance_test:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)

    /* Reset stdout capture */
    la      t0, conf_act_out_len
    sw      zero, 0(t0)

    /* Compile */
    la      a0, conf_host_ops
    la      a1, conf_files
    la      t0, conf_argv
    lw      a2, 0(t0)               /* entry_abs_path */
    la      a3, comp_test_out
    li      a4, 8192
    la      a5, comp_test_scratch
    li      a6, 98304
    call    itty_compile
    bnez    a1, .Lroct_comp_err

    /* Copy ITBC + any required /lib/itty/<name>.imod into comp_test_scratch */
    la      a0, comp_test_out
    la      a1, comp_test_scratch
    li      a2, 98304
    call    _conf_bundle_imods      /* -> (a0 = ram_base, a1 = err, a2 = used_file) */
    bnez    a1, .Lroct_bundle_err
    mv      s2, a0                  /* ram_base */
    mv      s3, a2                  /* used_file flag */

    /* Run VM inside isolated /tmp/ittytest_work */
    la      a0, _str_work_dir
    li      a7, DOS_SET_CWD
    ecall
    la      a0, conf_host_ops
    la      a1, conf_files
    la      a2, comp_test_scratch   /* ITBC + bundled .imods */
    la      t0, conf_argc
    lw      a3, 0(t0)
    la      a4, conf_argv
    mv      a5, s2                  /* ram_base */
    la      t0, comp_test_scratch
    li      t1, 98304
    add     t0, t0, t1
    sub     a6, t0, s2              /* ram_size */
    call    itty_vm_run
    mv      s0, a0                  /* actual_rc */

    /* Restore DOS CWD and wipe /tmp/ittytest_work if file module was imported */
    la      a0, conf_cwd_buf
    li      a7, DOS_SET_CWD
    ecall
    beqz    s3, .Lroct_check
    call    _conf_reset_work_dir
    j       .Lroct_check

.Lroct_bundle_err:
    mv      s0, a1                  /* actual_rc = load err */
    j       .Lroct_check

.Lroct_comp_err:
    mv      s0, a1                  /* actual_rc = compile err */

.Lroct_check:
    /* Compare RC */
    la      t0, conf_exp_rc
    lw      s1, 0(t0)
    bne     s0, s1, .Lroct_fail

    /* Compare stdout length & exact bytes */
    la      t0, conf_act_out_len
    lw      t1, 0(t0)
    la      t0, conf_exp_out_len
    lw      t2, 0(t0)
    bne     t1, t2, .Lroct_fail

    la      t3, conf_act_out
    la      t4, conf_exp_out
    add     t5, t3, t1
.Lroct_cmp:
    bgeu    t3, t5, .Lroct_pass
    lbu     t6, 0(t3)
    lbu     a0, 0(t4)
    bne     t6, a0, .Lroct_fail
    addi    t3, t3, 1
    addi    t4, t4, 1
    j       .Lroct_cmp

.Lroct_pass:
    la      t0, conf_passed
    lw      t1, 0(t0)
    addi    t1, t1, 1
    sw      t1, 0(t0)
    j       .Lroct_yield

.Lroct_fail:
    la      t0, conf_failed
    lw      t1, 0(t0)
    addi    t1, t1, 1
    sw      t1, 0(t0)

    la      a0, _str_fail_pfx
    call    test_puts
    la      a0, conf_test_name
    call    test_puts
    la      a0, _str_fail_rc
    call    test_puts
    mv      a0, s0
    call    test_puthex32
    la      a0, _str_fail_exp
    call    test_puts
    mv      a0, s1
    call    test_puthex32
    la      a0, _str_fail_ol
    call    test_puts
    la      t0, conf_act_out_len
    lw      a0, 0(t0)
    call    test_puthex32
    la      a0, _str_fail_exp
    call    test_puts
    la      t0, conf_exp_out_len
    lw      a0, 0(t0)
    call    test_puthex32
    la      a0, _str_nl
    call    test_puts

.Lroct_yield:
    li      a7, DOS_SYS_YIELD
    ecall

    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _run_one_conformance_test, . - _run_one_conformance_test


/* ----------------------------------------------------------------------------
 * Internal: _run_conformance_buf(a0 = buf_len) -> a0 = 0 (ok) | 1 (parse err)
 *   Parses and runs every @TEST block in `conf_test_buf[0..buf_len)`,
 *   accumulating into `conf_passed` and `conf_failed`.
 * ---------------------------------------------------------------------------- */
.type   _run_conformance_buf, @function
_run_conformance_buf:
    addi    sp, sp, -48
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)
    sw      s3, 28(sp)
    sw      s4, 24(sp)
    sw      s5, 20(sp)
    sw      s6, 16(sp)

    la      s0, conf_test_buf       /* cur */
    add     s1, s0, a0              /* end */
    li      s6, 0                   /* line_no */

    /* === Outer loop: scan for @TEST <name> === */
.Lrcf_outer:
    bgeu    s0, s1, .Lrcf_buf_done
    mv      s2, s0                  /* line_start */
    mv      a0, s0
    mv      a1, s1
    call    _next_line
    addi    s6, s6, 1               /* line_no++ */
    mv      s0, a0                  /* advance cur */
    mv      s3, a1                  /* stripped_len */
    beqz    s3, .Lrcf_outer         /* skip blank */
    lbu     t0, 0(s2)
    li      t1, '#'
    beq     t0, t1, .Lrcf_outer     /* skip comment */

    /* Expect "@TEST " */
    mv      a0, s2
    mv      a1, s3
    la      a2, _str_at_test
    call    _starts_with
    beqz    a0, .Lrcf_parse_err

    /* Copy test name (skip "@TEST " = 6 bytes) */
    addi    t0, s2, 6
    addi    t1, s3, -6
    li      t2, 63
    bleu    t1, t2, 1f
    mv      t1, t2
1:
    la      t3, conf_test_name
    add     t4, t0, t1
.Lrcf_nm:
    bgeu    t0, t4, .Lrcf_nm_done
    lbu     t5, 0(t0)
    sb      t5, 0(t3)
    addi    t0, t0, 1
    addi    t3, t3, 1
    j       .Lrcf_nm
.Lrcf_nm_done:
    sb      zero, 0(t3)

    /* Reset per-test state */
    la      t0, conf_argc; li t1, 1; sw t1, 0(t0)
    la      t0, conf_num_files; sw zero, 0(t0)
    la      t0, conf_files_dlen; sw zero, 0(t0)
    la      t0, conf_files; sw zero, 0(t0)
    la      t0, conf_exp_out_len; sw zero, 0(t0)
    li      s4, -1                  /* cur_file_idx = -1 */

    /* === Read @ARGS / @FILE / source lines until @EXPECT_RC === */
.Lrcf_src_loop:
    bgeu    s0, s1, .Lrcf_parse_err
    mv      s2, s0                  /* line_start */
    mv      a0, s0
    mv      a1, s1
    call    _next_line
    addi    s6, s6, 1
    mv      s0, a0
    mv      s3, a1                  /* stripped_len */
    mv      s5, a2                  /* has_lf */

    beqz    s3, .Lrcf_src_line      /* empty line inside source! */
    lbu     t0, 0(s2)
    li      t1, '@'
    bne     t0, t1, .Lrcf_src_line

    /* Directive starting with '@' */
    mv      a0, s2; mv a1, s3; la a2, _str_at_args; call _starts_with
    bnez    a0, .Lrcf_args

    mv      a0, s2; mv a1, s3; la a2, _str_at_file; call _starts_with
    bnez    a0, .Lrcf_file

    mv      a0, s2; mv a1, s3; la a2, _str_at_exprc; call _starts_with
    bnez    a0, .Lrcf_exprc
    j       .Lrcf_parse_err

.Lrcf_args:
    /* Split whitespace-separated args starting at s2 + 6 */
    addi    t0, s2, 6
    add     t1, s2, s3              /* end */
    la      t2, conf_args_buf       /* dst */
    li      t3, 1                   /* argc */
.Lrcf_arg_ws:
    bgeu    t0, t1, .Lrcf_arg_done
    lbu     t4, 0(t0)
    li      t5, ' '
    beq     t4, t5, .Lrcf_arg_skip
    li      t5, '\t'
    beq     t4, t5, .Lrcf_arg_skip
    /* Start of token */
    li      t5, CONF_MAX_ARGS
    bgeu    t3, t5, .Lrcf_arg_done
    la      t5, conf_argv
    slli    t6, t3, 2
    add     t5, t5, t6
    sw      t2, 0(t5)
    addi    t3, t3, 1
.Lrcf_arg_tok:
    bgeu    t0, t1, .Lrcf_arg_nul
    lbu     t4, 0(t0)
    li      t5, ' '
    beq     t4, t5, .Lrcf_arg_nul
    li      t5, '\t'
    beq     t4, t5, .Lrcf_arg_nul
    sb      t4, 0(t2)
    addi    t0, t0, 1
    addi    t2, t2, 1
    j       .Lrcf_arg_tok
.Lrcf_arg_nul:
    sb      zero, 0(t2)
    addi    t2, t2, 1
    j       .Lrcf_arg_ws
.Lrcf_arg_skip:
    addi    t0, t0, 1
    j       .Lrcf_arg_ws
.Lrcf_arg_done:
    la      t4, conf_argc
    sw      t3, 0(t4)
    j       .Lrcf_src_loop

.Lrcf_file:
    addi    a0, s2, 6
    addi    a1, s3, -6
    call    _add_or_select_file
    mv      s4, a0
    j       .Lrcf_src_loop

.Lrcf_src_line:
    /* If no @FILE yet, default to "main.ity" */
    bgez    s4, .Lrcf_src_append
    la      a0, _str_main_ity
    li      a1, 8
    call    _add_or_select_file
    mv      s4, a0

.Lrcf_src_append:
    /* Append stripped_len bytes + optional '\n' to conf_files_data & current file */
    la      t0, conf_files_dlen
    lw      t1, 0(t0)
    la      t2, conf_files_data
    add     t2, t2, t1
    mv      t3, s2
    add     t4, s2, s3
    li      t5, CONF_FILES_DATA_CAP
.Lrcf_scpy:
    bgeu    t3, t4, .Lrcf_slf
    bgeu    t1, t5, .Lrcf_sdone
    lbu     t6, 0(t3)
    sb      t6, 0(t2)
    addi    t3, t3, 1
    addi    t2, t2, 1
    addi    t1, t1, 1
    j       .Lrcf_scpy
.Lrcf_slf:
    beqz    s5, .Lrcf_sdone
    bgeu    t1, t5, .Lrcf_sdone
    li      t6, 0x0A
    sb      t6, 0(t2)
    addi    t1, t1, 1
.Lrcf_sdone:
    lw      t6, 0(t0)               /* old dlen */
    sw      t1, 0(t0)               /* new dlen */
    sub     t6, t1, t6              /* added bytes */
    la      t2, conf_files
    li      t3, 12
    mul     t3, s4, t3
    add     t2, t2, t3
    lw      t4, 8(t2)
    add     t4, t4, t6
    sw      t4, 8(t2)
    j       .Lrcf_src_loop

.Lrcf_exprc:
    /* Empty test defaults to empty main.ity */
    bgez    s4, .Lrcf_rc_val
    la      a0, _str_main_ity
    li      a1, 8
    call    _add_or_select_file
    mv      s4, a0

.Lrcf_rc_val:
    addi    a0, s2, 11              /* skip "@EXPECT_RC " */
    addi    a1, s3, -11
    call    _parse_rc
    la      t0, conf_exp_rc
    sw      a0, 0(t0)

    /* Expect "@EXPECT_OUTPUT" */
    bgeu    s0, s1, .Lrcf_parse_err
    mv      s2, s0
    mv      a0, s0
    mv      a1, s1
    call    _next_line
    addi    s6, s6, 1
    mv      s0, a0
    mv      s3, a1
    mv      a0, s2; mv a1, s3; la a2, _str_at_expout; call _starts_with
    beqz    a0, .Lrcf_parse_err

    /* === Read expected output lines until @END_TEST === */
.Lrcf_out_loop:
    bgeu    s0, s1, .Lrcf_parse_err
    mv      s2, s0
    mv      a0, s0
    mv      a1, s1
    call    _next_line
    addi    s6, s6, 1
    mv      s0, a0
    mv      s3, a1
    mv      s5, a2                  /* has_lf */

    beqz    s3, .Lrcf_out_app
    lbu     t0, 0(s2)
    li      t1, '@'
    bne     t0, t1, .Lrcf_out_app
    mv      a0, s2; mv a1, s3; la a2, _str_at_end; call _starts_with
    bnez    a0, .Lrcf_run_it
    j       .Lrcf_parse_err

.Lrcf_out_app:
    la      t0, conf_exp_out_len
    lw      t1, 0(t0)
    la      t2, conf_exp_out
    add     t2, t2, t1
    mv      t3, s2
    add     t4, s2, s3
    li      t5, CONF_OUT_CAP
.Lrcf_ocpy:
    bgeu    t3, t4, .Lrcf_olf
    bgeu    t1, t5, .Lrcf_odone
    lbu     t6, 0(t3)
    sb      t6, 0(t2)
    addi    t3, t3, 1
    addi    t2, t2, 1
    addi    t1, t1, 1
    j       .Lrcf_ocpy
.Lrcf_olf:
    beqz    s5, .Lrcf_odone
    bgeu    t1, t5, .Lrcf_odone
    li      t6, 0x0A
    sb      t6, 0(t2)
    addi    t1, t1, 1
.Lrcf_odone:
    sw      t1, 0(t0)
    j       .Lrcf_out_loop

.Lrcf_run_it:
    call    _run_one_conformance_test
    j       .Lrcf_outer

.Lrcf_buf_done:
    li      a0, 0
    j       .Lrcf_ret

.Lrcf_parse_err:
    la      t0, conf_failed
    lw      t1, 0(t0)
    addi    t1, t1, 1
    sw      t1, 0(t0)

    la      a0, _str_parse_err
    call    test_puts
    mv      a0, s6
    la      a1, conf_dec_buf
    li      a2, 16
    call    str_u32_to_dec
    la      a0, conf_dec_buf
    call    test_puts
    la      a0, _str_colon_sp
    call    test_puts
    /* Copy up to 40 chars of offending line into conf_test_name and print */
    mv      t0, s2
    li      t1, 40
    bleu    s3, t1, 1f
    mv      s3, t1
1:
    la      t2, conf_test_name
    add     t3, t0, s3
2:
    bgeu    t0, t3, 3f
    lbu     t4, 0(t0)
    sb      t4, 0(t2)
    addi    t0, t0, 1
    addi    t2, t2, 1
    j       2b
3:
    sb      zero, 0(t2)
    la      a0, conf_test_name
    call    test_puts
    la      a0, _str_nl
    call    test_puts
    li      a0, 1

.Lrcf_ret:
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
.size _run_conformance_buf, . - _run_conformance_buf


/* ----------------------------------------------------------------------------
 * Public: itty_run_conformance_args(a0 = argc, a1 = argv) -> a0 = 0 | 1
 *   Expands each path/wildcard argument via `lib/glob` (or defaults to
 *   `/lib/ittytest/*.ittytest` when `argc < 2`), prints each file as it runs,
 *   and prints the aggregated pass/fail summary.
 * ---------------------------------------------------------------------------- */
.global itty_run_conformance_args
.type   itty_run_conformance_args, @function
itty_run_conformance_args:
    addi    sp, sp, -48
    sw      ra, 44(sp)
    sw      s0, 40(sp)              /* argc / remaining pattern count */
    sw      s1, 36(sp)              /* argv / current arg ptr */
    sw      s2, 32(sp)              /* cur pattern cstr */
    sw      s3, 28(sp)              /* matched count for current pattern */
    sw      s4, 24(sp)              /* arg index */

    mv      s0, a0
    mv      s1, a1

    la      t0, conf_passed; sw zero, 0(t0)
    la      t0, conf_failed; sw zero, 0(t0)

    /* Get DOS CWD and open user OasisFS volume */
    la      a0, conf_cwd_buf
    li      a1, PATH_BUF_SIZE
    li      a7, DOS_GET_CWD
    ecall
    bltz    a0, .Lrca_io_err

    la      a0, conf_oafs_disk
    li      a1, DOS_USER_FS_SUPER_LBA
    call    oafs_disk_open
    bltz    a0, .Lrca_io_err

    /* Ensure clean /tmp/ittytest_work directory for file tests */
    call    _conf_reset_work_dir

    /* Default pattern if no CLI paths were provided */
    li      t0, 2
    bge     s0, t0, .Lrca_cli_args
    la      s2, _str_default_glob
    li      s4, 1
    li      s0, 2
    j       .Lrca_run_pat

.Lrca_cli_args:
    li      s4, 1
.Lrca_arg_loop:
    bge     s4, s0, .Lrca_summary
    slli    t0, s4, 2
    add     t0, s1, t0
    lw      s2, 0(t0)

.Lrca_run_pat:
    la      a0, conf_glob_ctx
    la      a1, conf_oafs_disk
    la      a2, conf_cwd_buf
    mv      a3, s2
    call    glob_open
    bltz    a0, .Lrca_glob_err

    li      s3, 0                   /* matched_files = 0 */
.Lrca_next_match:
    la      a0, conf_glob_ctx
    la      a1, conf_abs_path
    li      a2, PATH_BUF_SIZE
    call    glob_next
    bltz    a0, .Lrca_glob_err
    beqz    a0, .Lrca_pat_done

    /* Skip directories */
    andi    t0, a1, OAFS_FLAG_DIR
    bnez    t0, .Lrca_next_match

    addi    s3, s3, 1
    addi    sp, sp, -16
    sw      a3, 0(sp)

    /* Print file banner to console and serial */
    la      a0, _str_file_pfx
    call    test_puts
    la      a0, conf_abs_path
    call    test_puts
    la      a0, _str_file_sfx
    call    test_puts

    lw      a0, 0(sp)               /* head_lba */
    addi    sp, sp, 16
    la      a1, conf_test_buf
    li      a2, CONF_FILE_BUF_CAP
    call    _oafs_read_file_lba
    bltz    a0, .Lrca_read_err

    call    _run_conformance_buf
    j       .Lrca_next_match

.Lrca_read_err:
    la      t0, conf_failed
    lw      t1, 0(t0)
    addi    t1, t1, 1
    sw      t1, 0(t0)
    la      a0, _str_io_err
    call    test_puts
    j       .Lrca_next_match

.Lrca_glob_err:
    la      t0, conf_failed
    lw      t1, 0(t0)
    addi    t1, t1, 1
    sw      t1, 0(t0)
    la      a0, _str_io_err
    call    test_puts
    j       .Lrca_next_arg

.Lrca_pat_done:
    bnez    s3, .Lrca_next_arg
    la      t0, conf_failed
    lw      t1, 0(t0)
    addi    t1, t1, 1
    sw      t1, 0(t0)
    la      a0, _str_no_match
    call    test_puts
    mv      a0, s2
    call    test_puts
    la      a0, _str_nl
    call    test_puts

.Lrca_next_arg:
    addi    s4, s4, 1
    j       .Lrca_arg_loop

    /* === Print aggregated summary === */
.Lrca_summary:
    call    _conf_remove_work_dir
    la      a0, _str_sum_pfx
    call    test_puts
    la      t0, conf_passed
    lw      a0, 0(t0)
    la      a1, conf_dec_buf
    li      a2, 16
    call    str_u32_to_dec
    la      a0, conf_dec_buf
    call    test_puts
    la      a0, _str_sum_mid
    call    test_puts
    la      t0, conf_failed
    lw      a0, 0(t0)
    la      a1, conf_dec_buf
    li      a2, 16
    call    str_u32_to_dec
    la      a0, conf_dec_buf
    call    test_puts
    la      a0, _str_sum_end
    call    test_puts

    la      t0, conf_failed
    lw      t1, 0(t0)
    snez    a0, t1
    j       .Lrca_ret

.Lrca_io_err:
    la      a0, _str_io_err
    call    test_puts
    li      a0, 1

.Lrca_ret:
    lw      s4, 24(sp)
    lw      s3, 28(sp)
    lw      s2, 32(sp)
    lw      s1, 36(sp)
    lw      s0, 40(sp)
    lw      ra, 44(sp)
    addi    sp, sp, 48
    ret
.size itty_run_conformance_args, . - itty_run_conformance_args

.section .rodata.itty_conformance_str, "a", @progbits
_str_root_slash:    .asciz "/"
_str_main_ity:      .ascii "main.ity"
_str_at_test:       .asciz "@TEST "
_str_at_args:       .asciz "@ARGS "
_str_at_file:       .asciz "@FILE "
_str_at_exprc:      .asciz "@EXPECT_RC "
_str_at_expout:     .asciz "@EXPECT_OUTPUT"
_str_at_end:        .asciz "@END_TEST"
_str_fail_pfx:      .asciz "[FAIL] "
_str_fail_rc:       .asciz " rc="
_str_fail_exp:      .asciz " exp="
_str_fail_ol:       .asciz " outlen="
_str_nl:            .asciz "\n"
_str_sum_pfx:       .asciz "Conformance: "
_str_sum_mid:       .asciz " passed, "
_str_sum_end:       .asciz " failed.\n"
_str_io_err:        .asciz "[FAIL] cannot open/read conformance test file\n"
_str_no_match:      .asciz "[FAIL] no test files matched: "
_str_default_glob:  .asciz "/lib/itty/tests/*.ittytest"
_str_file_pfx:      .asciz "Running "
_str_file_sfx:      .asciz " ...\n"
_str_parse_err:     .asciz "[FAIL] malformed conformance test file at line "
_str_colon_sp:      .asciz ": "
_str_tmp_name:      .asciz "tmp"
_str_work_name:     .asciz "ittytest_work"
_str_work_dir:      .asciz "/tmp/ittytest_work"

/* ----------------------------------------------------------------------------
 * _conf_empty_dir(a0 = dir_file_ptr, a1 = depth)
 *   Recursively deletes all entries inside `dir_file_ptr` (bounded depth <= 8).
 * ---------------------------------------------------------------------------- */
.section .text.itty_conformance, "ax", @progbits
.type   _conf_empty_dir, @function
_conf_empty_dir:
    li      t0, 8
    bgeu    a1, t0, .Lced_early
    addi    sp, sp, -96             /* 0..47: name48, 48..63: sub_dir, 64..95: regs */
    sw      ra, 92(sp)
    sw      s0, 88(sp)
    sw      s1, 84(sp)
    mv      s0, a0                  /* dir_file */
    mv      s1, a1                  /* depth */

.Lced_loop:
    mv      a0, s0
    call    oafs_dir_rewind
    bltz    a0, .Lced_done
    mv      a0, s0
    mv      a1, sp                  /* name48 */
    call    oafs_dir_read
    bltz    a0, .Lced_done          /* EOF or error */
    andi    t0, a2, OAFS_FLAG_DIR
    beqz    t0, .Lced_del

    /* Recurse into subdirectory before deleting it */
    mv      a0, s0
    addi    a1, sp, 48
    mv      a2, sp
    call    oafs_dir_open
    bltz    a0, .Lced_done
    addi    a0, sp, 48
    addi    a1, s1, 1
    call    _conf_empty_dir

.Lced_del:
    mv      a0, s0
    mv      a1, sp
    call    oafs_dir_delete
    bgez    a0, .Lced_loop

.Lced_done:
    lw      s1, 84(sp)
    lw      s0, 88(sp)
    lw      ra, 92(sp)
    addi    sp, sp, 96
.Lced_early:
    ret
.size _conf_empty_dir, . - _conf_empty_dir

/* ----------------------------------------------------------------------------
 * _conf_reset_work_dir()
 *   Re-opens `conf_oafs_disk`, ensures `/tmp` and `/tmp/ittytest_work` exist,
 *   and recursively empties `/tmp/ittytest_work`.
 * ---------------------------------------------------------------------------- */
.type   _conf_reset_work_dir, @function
_conf_reset_work_dir:
    addi    sp, sp, -64             /* 0..15: root/tmp, 16..31: work, 32..63: regs */
    sw      ra, 60(sp)

    la      a0, conf_oafs_disk
    li      a1, DOS_USER_FS_SUPER_LBA
    call    oafs_disk_open
    bltz    a0, .Lcrw_ret

    la      a0, conf_oafs_disk
    mv      a1, sp
    call    oafs_file_open_root
    bltz    a0, .Lcrw_ret

    /* Open or create /tmp */
    mv      a0, sp
    addi    a1, sp, 16
    la      a2, _str_tmp_name
    call    oafs_dir_open
    bgez    a0, .Lcrw_tmp_ok
    li      t0, OAFS_ERR_NOT_FOUND
    bne     a0, t0, .Lcrw_ret
    mv      a0, sp
    addi    a1, sp, 16
    la      a2, _str_tmp_name
    li      a3, OAFS_FLAG_DIR
    li      a4, OAFS_TYPE_NONE
    call    oafs_dir_create
    bltz    a0, .Lcrw_ret
.Lcrw_tmp_ok:
    lw      t0, 16(sp); sw t0,  0(sp)
    lw      t0, 20(sp); sw t0,  4(sp)
    lw      t0, 24(sp); sw t0,  8(sp)
    lw      t0, 28(sp); sw t0, 12(sp)

    /* Open or create /tmp/ittytest_work */
    mv      a0, sp
    addi    a1, sp, 16
    la      a2, _str_work_name
    call    oafs_dir_open
    bgez    a0, .Lcrw_empty
    li      t0, OAFS_ERR_NOT_FOUND
    bne     a0, t0, .Lcrw_ret
    mv      a0, sp
    addi    a1, sp, 16
    la      a2, _str_work_name
    li      a3, OAFS_FLAG_DIR
    li      a4, OAFS_TYPE_NONE
    call    oafs_dir_create
    j       .Lcrw_ret

.Lcrw_empty:
    addi    a0, sp, 16
    li      a1, 0
    call    _conf_empty_dir

.Lcrw_ret:
    lw      ra, 60(sp)
    addi    sp, sp, 64
    ret
.size _conf_reset_work_dir, . - _conf_reset_work_dir

/* ----------------------------------------------------------------------------
 * _conf_remove_work_dir()
 *   Best-effort deletes empty `/tmp/ittytest_work` at end of conformance run.
 * ---------------------------------------------------------------------------- */
.type   _conf_remove_work_dir, @function
_conf_remove_work_dir:
    addi    sp, sp, -48             /* 0..15: root, 16..31: tmp, 32..47: regs */
    sw      ra, 44(sp)
    la      a0, conf_oafs_disk
    mv      a1, sp
    call    oafs_file_open_root
    bltz    a0, .Lcrm_ret
    mv      a0, sp
    addi    a1, sp, 16
    la      a2, _str_tmp_name
    call    oafs_dir_open
    bltz    a0, .Lcrm_ret
    addi    a0, sp, 16
    la      a1, _str_work_name
    call    oafs_dir_delete
.Lcrm_ret:
    lw      ra, 44(sp)
    addi    sp, sp, 48
    ret
.size _conf_remove_work_dir, . - _conf_remove_work_dir
