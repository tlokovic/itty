/*
 * ============================================================================
 * Oasis32 Test Harness — DOS Console Sink (`test_sink_dos.S`)
 * ============================================================================
 * Implements the `oasis32_test_harness` link-time sink contract for DOS
 * executables (returns cleanly to Oasis32 DOS instead of halting):
 *   - `test_sink_puts(a0=cstr)`     : prints via `DOS_CONSOLE_PUTS`
 *   - `test_sink_set_led(a0=mask)`  : no-op under DOS
 *   - `test_sink_fail_exit()`       : unwinds to saved `_start` frame, ret 1
 *
 * Usage in `_start`:
 *   Save `ra`, `sp`, `s0`-`s11` via `test_sink_dos_run(a0=fn)` which calls
 *   `fn()`. If `fn` returns normally, `test_sink_dos_run` returns `0`; if any
 *   assertion fails and jumps to `test_sink_fail_exit`, `test_sink_dos_run`
 *   restores its saved frame and returns `1`.
 * ============================================================================
 */

#include "dos_abi.h"

.section .bss.test_sink_dos, "aw", @nobits
.balign 4
_dos_sink_jmpbuf:
    .space  56      /* ra(0), sp(4), s0..s11 (8..52) */

/* ----------------------------------------------------------------------------
 * test_sink_dos_run(a0 = fn) -> a0 (0 on pass, 1 on test_fail)
 * ---------------------------------------------------------------------------- */
.section .text.test_sink_dos_run, "ax", @progbits
.global test_sink_dos_run
.type   test_sink_dos_run, @function
test_sink_dos_run:
    la      t0, _dos_sink_jmpbuf
    sw      ra,  0(t0)
    sw      sp,  4(t0)
    sw      s0,  8(t0)
    sw      s1, 12(t0)
    sw      s2, 16(t0)
    sw      s3, 20(t0)
    sw      s4, 24(t0)
    sw      s5, 28(t0)
    sw      s6, 32(t0)
    sw      s7, 36(t0)
    sw      s8, 40(t0)
    sw      s9, 44(t0)
    sw      s10, 48(t0)
    sw      s11, 52(t0)

    jalr    ra, a0, 0

    la      t0, _dos_sink_jmpbuf
    lw      ra,  0(t0)
    lw      sp,  4(t0)
    li      a0, 0
    ret
.size test_sink_dos_run, . - test_sink_dos_run

/* ----------------------------------------------------------------------------
 * test_sink_puts(a0 = cstr)
 *   Prints NUL-terminated string `a0` to both the DOS console and UART serial
 *   (expanding '\n' to "\r\n" on serial for easy host capture).
 * ---------------------------------------------------------------------------- */
.section .text.test_sink_puts, "ax", @progbits
.global test_sink_puts
.type   test_sink_puts, @function
test_sink_puts:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    mv      s0, a0

    /* DOS console */
    li      a7, DOS_CONSOLE_PUTS
    ecall

    /* Serial console (LF -> CRLF) */
.Ltsdp_ser_loop:
    lbu     a0, 0(s0)
    beqz    a0, .Ltsdp_done
    li      t0, '\n'
    bne     a0, t0, .Ltsdp_ser_emit
    li      a0, '\r'
    li      a7, BIOS_SERIAL_WRITE
    ecall
    li      a0, '\n'
.Ltsdp_ser_emit:
    li      a7, BIOS_SERIAL_WRITE
    ecall
    addi    s0, s0, 1
    j       .Ltsdp_ser_loop

.Ltsdp_done:
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size test_sink_puts, . - test_sink_puts

/* ----------------------------------------------------------------------------
 * test_sink_set_led(a0 = mask) — no-op under DOS
 * ---------------------------------------------------------------------------- */
.section .text.test_sink_set_led, "ax", @progbits
.global test_sink_set_led
.type   test_sink_set_led, @function
test_sink_set_led:
    ret
.size test_sink_set_led, . - test_sink_set_led

/* ----------------------------------------------------------------------------
 * test_sink_fail_exit() — restores `test_sink_dos_run` frame and returns 1
 * ---------------------------------------------------------------------------- */
.section .text.test_sink_fail_exit, "ax", @progbits
.global test_sink_fail_exit
.type   test_sink_fail_exit, @function
test_sink_fail_exit:
    la      t0, _dos_sink_jmpbuf
    lw      ra,  0(t0)
    lw      sp,  4(t0)
    lw      s0,  8(t0)
    lw      s1, 12(t0)
    lw      s2, 16(t0)
    lw      s3, 20(t0)
    lw      s4, 24(t0)
    lw      s5, 28(t0)
    lw      s6, 32(t0)
    lw      s7, 36(t0)
    lw      s8, 40(t0)
    lw      s9, 44(t0)
    lw      s10, 48(t0)
    lw      s11, 52(t0)
    li      a0, 1
    ret
.size test_sink_fail_exit, . - test_sink_fail_exit
