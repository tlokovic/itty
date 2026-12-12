/*
 * ============================================================================
 * ittytest — Itty Conformance Test Runner for Oasis32 DOS (Stand-in)
 * ============================================================================
 */

#include "dos_abi.h"

.section .text.entry, "ax"
.global _start
.type   _start, @function
_start:
    addi    sp, sp, -16
    sw      ra, 12(sp)

    la      a0, str_msg
    li      a7, DOS_CONSOLE_PUTS
    ecall

    li      a0, 0
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _start, . - _start

.section .rodata
str_msg:    .asciz "Coming soon...\n"
