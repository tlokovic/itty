/*
 * ============================================================================
 * itty_vm_stub — Standalone OAEX Runtime Stub for Compiled Itty Programs
 * ============================================================================
 * Linked as a normal DOS executable (`OAEX`) with ZERO `.bss`.
 * `ittyc` appends a compiled `"ITBC"` bytecode blob immediately at
 * `__payload_end`, patches `payload_sz` and `crc32` in the 32-byte `OAEX`
 * header, and writes the combined file as a genuine Oasis32 DOS executable.
 *
 * At runtime, `_start` reads `ITBC_HDR_OFF_TOTAL_SIZE` at `__payload_end`,
 * carves the VM context, stacks, and Cheney semi-spaces from
 * `[__payload_end + total_size, sp - 4096)`, and runs `itty_vm_run`.
 * ============================================================================
 */

#include "dos_abi.h"
#include "itty_vm.h"

.section .text.entry, "ax"
.global _start
.type   _start, @function
_start:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)

    mv      s0, a0                  /* argc */
    mv      s1, a1                  /* argv */

    /* Appended ITBC blob starts right at __payload_end */
    la      a2, __payload_end
    lw      t0, ITBC_HDR_OFF_TOTAL_SIZE(a2)
    add     a5, a2, t0              /* ram_base = __payload_end + total_size */
    addi    a5, a5, 15
    andi    a5, a5, -16             /* 16-byte aligned */

    /* Leave 4 KB stack reserve below current sp */
    li      t1, 4096
    sub     t1, sp, t1
    bgeu    a5, t1, .Lstub_oom
    sub     a6, t1, a5              /* ram_size */

    la      a0, _stub_host_ops
    li      a1, 0                   /* host_ctx (unused) */
    /* a2 = itbc_blob (__payload_end) */
    mv      a3, s0                  /* argc */
    mv      a4, s1                  /* argv */
    call    itty_vm_run
    j       .Lstub_ret

.Lstub_oom:
    la      a0, _stub_str_oom
    li      a7, DOS_CONSOLE_PUTS
    ecall
    li      a0, ITTY_ERR_RESOURCE
.Lstub_ret:
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _start, . - _start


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

.section .text._stub_write_error, "ax", @progbits
.type   _stub_write_error, @function
_stub_write_error:
    mv      a0, a1                  /* a1 = cstr */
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
_stub_str_oom:  .asciz "ERROR: ERR_RESOURCE\n"
.balign 4
_stub_host_ops:
    .word   0                       /* read_file (unused) */
    .word   _stub_write_stdout
    .word   _stub_write_error
    .word   _stub_yield
