/*
 * ============================================================================
 * itty_vm_stub — Standalone OAEX Runtime Stub for Compiled Itty Programs
 * ============================================================================
 * Linked as a normal DOS executable (`OAEX`) with ZERO `.bss`.
 * `ittyc` appends a compiled `"ITBC"` bytecode blob immediately at
 * `__payload_end`, patches `payload_sz` and `crc32` in the 32-byte `OAEX`
 * header, and writes the combined file as a genuine Oasis32 DOS executable.
 *
 * At runtime, `_start` reserves a 1 KB crash-log capture buffer right at
 * `ram_base`, carves the VM context, stacks, and Cheney semi-spaces from
 * `[ram_base + 1024, sp - 4096)`, and runs `itty_vm_run`. If the VM crashes
 * (non-zero exit with captured error text), the freed VM arena is reused to
 * open OasisFS and best-effort write `/tmp/error`.
 * ============================================================================
 */

#include "dos_abi.h"
#include "itty_vm.h"
#include "oafs.h"

#define STUB_CRASH_BUF_SIZE         1024
#define STUB_CRASH_OFF_LEN          0x00    /* u32 */
#define STUB_CRASH_OFF_DATA         0x04    /* 1020 bytes */
#define STUB_CRASH_DATA_CAP         (STUB_CRASH_BUF_SIZE - 4)

.section .text.entry, "ax"
.global _start
.type   _start, @function
_start:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)

    mv      s0, a0                  /* argc */
    mv      s1, a1                  /* argv */

    /* Appended ITBC blob + optional bundled .imod blobs start at __payload_end */
    la      a0, __payload_end
    li      t1, 4096
    sub     a1, sp, t1
    call    itty_vm_imods_end       /* -> (a0 = mods_end, a1 = err) */
    bnez    a1, .Lstub_bad_load
    mv      s2, a0                  /* s2 = crash_ctx (16B-aligned ram_base) */

    /* Reserve 1 KB for crash_ctx; VM arena starts at s2 + 1024 */
    addi    a5, s2, STUB_CRASH_BUF_SIZE
    li      t1, 4096
    sub     t1, sp, t1
    bgeu    a5, t1, .Lstub_oom
    sub     a6, t1, a5              /* ram_size */

    /* Clear crash_ctx->len & initialize per-run bindings (anchors time) */
    sw      zero, STUB_CRASH_OFF_LEN(s2)
    call    itty_oasis32_ext_init

    la      a0, _stub_host_ops
    mv      a1, s2                  /* host_ctx = crash_ctx */
    la      a2, __payload_end       /* itbc_blob */
    mv      a3, s0                  /* argc */
    mv      a4, s1                  /* argv */
    addi    a5, s2, STUB_CRASH_BUF_SIZE
    li      t1, 4096
    sub     t1, sp, t1
    sub     a6, t1, a5              /* ram_size */
    call    itty_vm_run
    mv      s3, a0                  /* preserve exit code */

    /* Flush captured error text to /tmp/error on crash (best-effort) */
    beqz    s3, .Lstub_done
    lw      t0, STUB_CRASH_OFF_LEN(s2)
    beqz    t0, .Lstub_done
    mv      a0, s2                  /* crash_ctx */
    addi    a1, s2, STUB_CRASH_BUF_SIZE /* freed VM arena for oafs structs */
    call    _stub_write_crash_file

.Lstub_done:
    mv      a0, s3
    j       .Lstub_ret

.Lstub_bad_load:
    li      a0, ITTY_ERR_LOAD
    j       .Lstub_ret

.Lstub_oom:
    la      a0, _stub_str_oom
    li      a7, DOS_CONSOLE_PUTS
    ecall
    li      a0, ITTY_ERR_RESOURCE
.Lstub_ret:
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _start, . - _start


/* ----------------------------------------------------------------------------
 * _stub_write_crash_file(a0 = crash_ctx, a1 = scratch_base)
 *   Best-effort creates `/tmp` if missing and overwrites `/tmp/error`.
 *   Uses `scratch_base` (freed VM arena) for `oafs_disk` + `oafs_file`s.
 * ---------------------------------------------------------------------------- */
.section .text._stub_write_crash_file, "ax", @progbits
.type   _stub_write_crash_file, @function
_stub_write_crash_file:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)

    mv      s0, a0                  /* crash_ctx */
    mv      s1, a1                  /* oafs_disk (1040 B) */
    addi    s2, s1, OAFS_DISK_SIZE  /* root_dir / tmp_dir (16 B) */
    addi    s3, s2, OAFS_FILE_SIZE  /* crash_file (16 B) */

    mv      a0, s1
    li      a1, DOS_USER_FS_SUPER_LBA
    call    oafs_disk_open
    bltz    a0, .Lwcf_ret

    mv      a0, s1
    mv      a1, s2
    call    oafs_file_open_root
    bltz    a0, .Lwcf_ret

    /* Open or create /tmp */
    mv      a0, s2                  /* parent = root */
    mv      a1, s3                  /* out = tmp_dir */
    la      a2, _stub_str_tmp
    call    oafs_dir_open
    bgez    a0, .Lwcf_tmp_chk
    li      t0, OAFS_ERR_NOT_FOUND
    bne     a0, t0, .Lwcf_ret
    mv      a0, s2
    mv      a1, s3
    la      a2, _stub_str_tmp
    li      a3, OAFS_FLAG_DIR
    li      a4, OAFS_TYPE_NONE
    call    oafs_dir_create
    bltz    a0, .Lwcf_ret
    j       .Lwcf_tmp_ok

.Lwcf_tmp_chk:
    andi    t0, a1, OAFS_FLAG_DIR
    beqz    t0, .Lwcf_ret

.Lwcf_tmp_ok:
    /* Copy tmp_dir (s3) -> s2 so s3 is free for crash_file */
    lw      t0,  0(s3); sw t0,  0(s2)
    lw      t0,  4(s3); sw t0,  4(s2)
    lw      t0,  8(s3); sw t0,  8(s2)
    lw      t0, 12(s3); sw t0, 12(s2)

    /* Open+truncate or create /tmp/error */
    mv      a0, s2
    mv      a1, s3
    la      a2, _stub_str_crash
    call    oafs_dir_open
    bltz    a0, .Lwcf_create
    andi    t0, a1, OAFS_FLAG_DIR
    bnez    t0, .Lwcf_ret
    mv      a0, s3
    call    oafs_file_truncate
    bltz    a0, .Lwcf_ret
    j       .Lwcf_write

.Lwcf_create:
    li      t0, OAFS_ERR_NOT_FOUND
    bne     a0, t0, .Lwcf_ret
    mv      a0, s2
    mv      a1, s3
    la      a2, _stub_str_crash
    li      a3, 0
    li      a4, OAFS_TYPE_TEXT
    call    oafs_dir_create
    bltz    a0, .Lwcf_ret

.Lwcf_write:
    mv      a0, s3
    addi    a1, s0, STUB_CRASH_OFF_DATA
    lw      a2, STUB_CRASH_OFF_LEN(s0)
    call    oafs_file_write

.Lwcf_ret:
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _stub_write_crash_file, . - _stub_write_crash_file


/* ----------------------------------------------------------------------------
 * _stub_write_stdout(a0 = ctx, a1 = bytes_ptr, a2 = len)
 *   Prints raw bytes via DOS_CONSOLE_PUTS in 63-byte NUL-terminated chunks
 *   (skipping embedded 0x00 bytes so remaining bytes still print).
 * ---------------------------------------------------------------------------- */
.section .text._stub_write_stdout, "ax", @progbits
.type   _stub_write_stdout, @function
_stub_write_stdout:
    addi    sp, sp, -80             /* 64B chunk buf at 0(sp), regs at 64..79 */
    sw      ra, 76(sp)
    sw      s0, 72(sp)
    sw      s1, 68(sp)

    mv      s0, a1                  /* cur */
    add     s1, a1, a2              /* end */

.Lsws_outer:
    bgeu    s0, s1, .Lsws_done
    mv      t0, sp                  /* dst */
    addi    t1, sp, 63              /* dst_limit */
.Lsws_chunk:
    bgeu    s0, s1, .Lsws_flush
    bgeu    t0, t1, .Lsws_flush
    lbu     t2, 0(s0)
    addi    s0, s0, 1
    beqz    t2, .Lsws_chunk         /* skip interior NUL */
    sb      t2, 0(t0)
    addi    t0, t0, 1
    j       .Lsws_chunk
.Lsws_flush:
    beq     t0, sp, .Lsws_outer
    sb      zero, 0(t0)
    mv      a0, sp
    li      a7, DOS_CONSOLE_PUTS
    ecall
    j       .Lsws_outer

.Lsws_done:
    lw      s1, 68(sp)
    lw      s0, 72(sp)
    lw      ra, 76(sp)
    addi    sp, sp, 80
    ret
.size _stub_write_stdout, . - _stub_write_stdout


/* ----------------------------------------------------------------------------
 * _stub_write_error(a0 = crash_ctx, a1 = cstr)
 *   Tees NUL-terminated error text to DOS_CONSOLE_PUTS and crash_ctx->buf.
 * ---------------------------------------------------------------------------- */
.section .text._stub_write_error, "ax", @progbits
.type   _stub_write_error, @function
_stub_write_error:
    /* Restore DOS GUI before printing first diagnostic line on fatal error */
    lw      t0, STUB_CRASH_OFF_LEN(a0)
    bnez    t0, .Lswe_buf
    addi    sp, sp, -16
    sw      a0, 0(sp)
    sw      a1, 4(sp)
    li      a0, 1
    li      a7, DOS_SET_GUI_ENABLED
    ecall
    lw      a0, 0(sp)
    lw      a1, 4(sp)
    addi    sp, sp, 16
    li      t0, 0
.Lswe_buf:
    /* Append to crash_ctx->buf (up to STUB_CRASH_DATA_CAP) */
    li      t1, STUB_CRASH_DATA_CAP
    addi    t2, a0, STUB_CRASH_OFF_DATA
    add     t2, t2, t0
    mv      t3, a1
.Lswe_cpy:
    bgeu    t0, t1, .Lswe_puts
    lbu     t4, 0(t3)
    beqz    t4, .Lswe_puts
    sb      t4, 0(t2)
    addi    t0, t0, 1
    addi    t2, t2, 1
    addi    t3, t3, 1
    j       .Lswe_cpy
.Lswe_puts:
    sw      t0, STUB_CRASH_OFF_LEN(a0)
    mv      a0, a1
    li      a7, DOS_CONSOLE_PUTS
    ecall
    ret
.size _stub_write_error, . - _stub_write_error

.section .text._stub_yield, "ax", @progbits
.type   _stub_yield, @function
_stub_yield:
    li      a7, DOS_SYS_YIELD
    ecall
    ret
.size _stub_yield, . - _stub_yield

.section .rodata._stub_host_ops, "a", @progbits
_stub_str_oom:      .asciz "ERROR: ERR_RESOURCE\n"
_stub_str_tmp:      .asciz "tmp"
_stub_str_crash:    .asciz "error"
.balign 4
_stub_host_ops:
    .word   0                       /* read_file (unused) */
    .word   _stub_write_stdout
    .word   _stub_write_error
    .word   _stub_yield
    .word   itty_oasis32_call_ext
