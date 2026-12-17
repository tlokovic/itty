/*
 * ============================================================================
 * ittytest — Itty Unit & Conformance Test Runner for Oasis32 DOS
 * ============================================================================
 * Usage:
 *   ittytest                       Run unit tests + /lib/itty/tests/*.ittytest
 *   ittytest <path_or_glob ...>    Run unit tests + matching .ittytest file(s)
 *
 * Returns 0 on all-pass, 1 on any failure.
 * ============================================================================
 */

#include "dos_abi.h"

.section .text.entry, "ax"
.global _start
.type   _start, @function
_start:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    mv      s0, a0                  /* argc */
    mv      s1, a1                  /* argv */

    /* Zero .bss [__bss_start, __bss_end) */
    la      t0, __bss_start
    la      t1, __bss_end
.Lbss_zero:
    bgeu    t0, t1, .Lbss_done
    sw      zero, 0(t0)
    addi    t0, t0, 4
    j       .Lbss_zero
.Lbss_done:

    la      a0, str_banner
    call    test_puts

    la      a0, _run_all_tests
    call    test_sink_dos_run
    bnez    a0, .Ldone

    /* Conformance suite(s): argv[1..argc-1] or default /lib/itty/tests/*.ittytest */
    mv      a0, s0
    mv      a1, s1
    call    itty_run_conformance_args
    bnez    a0, .Ldone

.Lall_pass:
    la      a0, str_all_pass
    call    test_puts
    li      a0, 0

.Ldone:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _start, . - _start

.section .text._run_all_tests, "ax", @progbits
.type   _run_all_tests, @function
_run_all_tests:
    addi    sp, sp, -16
    sw      ra, 12(sp)

    call    test_itty_arith_unit
    call    test_itty_gc_unit
    call    test_itty_lex_unit
    call    test_itty_compile_unit
    call    test_itty_vm_unit
    call    test_itty_imod_unit

    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _run_all_tests, . - _run_all_tests

.section .rodata
str_banner:     .asciz "=== ittytest ===\n"
str_all_pass:   .asciz "All tests passed.\n"
