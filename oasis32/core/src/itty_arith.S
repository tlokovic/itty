/*
 * ============================================================================
 * Itty Runtime — Pure 31-Bit Tagged Signed Arithmetic & Shifts
 * ============================================================================
 * All inputs are tagged 31-bit signed fixnums (`val << 1`, bit 0 == 0).
 * All functions are pure leaves returning:
 *   a0 = tagged 31-bit fixnum result (0 on error)
 *   a1 = ITTY_ERR_OK (0) or ITTY_ERR_DOMAIN (7)
 *
 * Reference: oasis32/README.md §6.2, README.md §val module
 * ============================================================================
 */

#include "itty_val.h"

/* ----------------------------------------------------------------------------
 * itty_arith_add(a0 = a_tag, a1 = b_tag) -> (a0 = sum_tag, a1 = err)
 * ---------------------------------------------------------------------------- */
.section .text.itty_arith_add, "ax", @progbits
.global itty_arith_add
.type   itty_arith_add, @function
itty_arith_add:
    add     t0, a0, a1
    xor     t1, a0, t0
    xor     t2, a1, t0
    and     t1, t1, t2
    bltz    t1, .Ladd_ovf
    mv      a0, t0
    li      a1, ITTY_ERR_OK
    ret
.Ladd_ovf:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.size itty_arith_add, . - itty_arith_add


/* ----------------------------------------------------------------------------
 * itty_arith_sub(a0 = a_tag, a1 = b_tag) -> (a0 = diff_tag, a1 = err)
 * ---------------------------------------------------------------------------- */
.section .text.itty_arith_sub, "ax", @progbits
.global itty_arith_sub
.type   itty_arith_sub, @function
itty_arith_sub:
    sub     t0, a0, a1
    xor     t1, a0, a1
    xor     t2, a0, t0
    and     t1, t1, t2
    bltz    t1, .Lsub_ovf
    mv      a0, t0
    li      a1, ITTY_ERR_OK
    ret
.Lsub_ovf:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.size itty_arith_sub, . - itty_arith_sub


/* ----------------------------------------------------------------------------
 * itty_arith_neg(a0 = a_tag) -> (a0 = neg_tag, a1 = err)
 * ---------------------------------------------------------------------------- */
.section .text.itty_arith_neg, "ax", @progbits
.global itty_arith_neg
.type   itty_arith_neg, @function
itty_arith_neg:
    li      t0, ITTY_FIX_MIN
    beq     a0, t0, .Lneg_ovf
    neg     a0, a0
    li      a1, ITTY_ERR_OK
    ret
.Lneg_ovf:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.size itty_arith_neg, . - itty_arith_neg


/* ----------------------------------------------------------------------------
 * itty_arith_mul(a0 = a_tag, a1 = b_tag) -> (a0 = prod_tag, a1 = err)
 *   (hi, lo) = (2*a) * b = 2*(a*b). Fits in signed 31-bit iff hi == (lo >> 31).
 * ---------------------------------------------------------------------------- */
.section .text.itty_arith_mul, "ax", @progbits
.global itty_arith_mul
.type   itty_arith_mul, @function
itty_arith_mul:
    srai    t0, a1, 1
    mul     t1, a0, t0
    mulh    t2, a0, t0
    srai    t3, t1, 31
    bne     t2, t3, .Lmul_ovf
    mv      a0, t1
    li      a1, ITTY_ERR_OK
    ret
.Lmul_ovf:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.size itty_arith_mul, . - itty_arith_mul


/* ----------------------------------------------------------------------------
 * itty_arith_div(a0 = a_tag, a1 = b_tag) -> (a0 = quot_tag, a1 = err)
 * ---------------------------------------------------------------------------- */
.section .text.itty_arith_div, "ax", @progbits
.global itty_arith_div
.type   itty_arith_div, @function
itty_arith_div:
    beqz    a1, .Ldiv_err
    li      t0, ITTY_FIX_MIN
    bne     a0, t0, .Ldiv_go
    li      t1, ITTY_FIX_NEG_ONE
    beq     a1, t1, .Ldiv_err
.Ldiv_go:
    srai    t0, a0, 1
    srai    t1, a1, 1
    div     t0, t0, t1
    slli    a0, t0, 1
    li      a1, ITTY_ERR_OK
    ret
.Ldiv_err:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.size itty_arith_div, . - itty_arith_div


/* ----------------------------------------------------------------------------
 * itty_arith_mod(a0 = a_tag, a1 = b_tag) -> (a0 = rem_tag, a1 = err)
 *   (2a) % (2b) == 2(a % b), and RV32 rem(0x80000000, -2) == 0.
 * ---------------------------------------------------------------------------- */
.section .text.itty_arith_mod, "ax", @progbits
.global itty_arith_mod
.type   itty_arith_mod, @function
itty_arith_mod:
    beqz    a1, .Lmod_err
    rem     a0, a0, a1
    li      a1, ITTY_ERR_OK
    ret
.Lmod_err:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.size itty_arith_mod, . - itty_arith_mod


/* ----------------------------------------------------------------------------
 * itty_arith_muldiv(a0 = a_tag, a1 = b_tag, a2 = c_tag) -> (a0 = q_tag, a1 = err)
 *   Computes trunc((a * b) / c) with 64-bit signed intermediate.
 * ---------------------------------------------------------------------------- */
.section .text.itty_arith_muldiv, "ax", @progbits
.global itty_arith_muldiv
.type   itty_arith_muldiv, @function
itty_arith_muldiv:
    beqz    a2, .Lmd_err

    srai    a0, a0, 1               /* a_raw */
    srai    a1, a1, 1               /* b_raw */
    srai    a2, a2, 1               /* c_raw */

    mul     t0, a0, a1              /* lo */
    mulh    t1, a0, a1              /* hi */
    xor     t2, t1, a2              /* sign bit (< 0 iff result negative) */

    /* Unsigned 64-bit magnitude of (t1, t0) */
    bgez    t1, .Lmd_pos_prod
    neg     t0, t0
    sltu    t3, zero, t0            /* borrow = (lo != 0) */
    sub     t1, zero, t1
    sub     t1, t1, t3
.Lmd_pos_prod:

    /* Unsigned 32-bit magnitude of c in t4 */
    mv      t4, a2
    bgez    t4, .Lmd_pos_c
    neg     t4, t4
.Lmd_pos_c:

    /* If u_hi >= u_c, quotient >= 2^32 (overflows signed 31-bit) */
    bgeu    t1, t4, .Lmd_err

    /* 32-iteration restoring unsigned 64/32 division: (t1, t0) / t4 -> q in t0 */
    li      t3, 32
.Lmd_loop:
    srli    t5, t1, 31              /* carry out of hi */
    slli    t1, t1, 1
    srli    t6, t0, 31              /* carry from lo into hi */
    or      t1, t1, t6
    slli    t0, t0, 1
    bnez    t5, .Lmd_sub
    bltu    t1, t4, .Lmd_next
.Lmd_sub:
    sub     t1, t1, t4
    ori     t0, t0, 1
.Lmd_next:
    addi    t3, t3, -1
    bnez    t3, .Lmd_loop

    /* Range-check unsigned quotient t0 against 31-bit signed bounds */
    bltz    t2, .Lmd_neg_res
    li      t3, 0x3FFFFFFF          /* INT31_MAX */
    bgtu    t0, t3, .Lmd_err
    slli    a0, t0, 1
    li      a1, ITTY_ERR_OK
    ret

.Lmd_neg_res:
    li      t3, 0x40000000          /* |INT31_MIN| */
    bgtu    t0, t3, .Lmd_err
    neg     t0, t0
    slli    a0, t0, 1
    li      a1, ITTY_ERR_OK
    ret

.Lmd_err:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.size itty_arith_muldiv, . - itty_arith_muldiv


/* ----------------------------------------------------------------------------
 * itty_arith_shl(a0 = a_tag, a1 = n_tag) -> (a0 = res_tag, a1 = err)
 * ---------------------------------------------------------------------------- */
.section .text.itty_arith_shl, "ax", @progbits
.global itty_arith_shl
.type   itty_arith_shl, @function
itty_arith_shl:
    srai    t0, a1, 1
    li      t1, 31
    bgeu    t0, t1, .Lshl_err
    sll     a0, a0, t0
    li      a1, ITTY_ERR_OK
    ret
.Lshl_err:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.size itty_arith_shl, . - itty_arith_shl


/* ----------------------------------------------------------------------------
 * itty_arith_shr_s(a0 = a_tag, a1 = n_tag) -> (a0 = res_tag, a1 = err)
 * ---------------------------------------------------------------------------- */
.section .text.itty_arith_shr_s, "ax", @progbits
.global itty_arith_shr_s
.type   itty_arith_shr_s, @function
itty_arith_shr_s:
    srai    t0, a1, 1
    li      t1, 31
    bgeu    t0, t1, .Lshrs_err
    sra     a0, a0, t0
    andi    a0, a0, -2
    li      a1, ITTY_ERR_OK
    ret
.Lshrs_err:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.size itty_arith_shr_s, . - itty_arith_shr_s


/* ----------------------------------------------------------------------------
 * itty_arith_shr_u(a0 = a_tag, a1 = n_tag) -> (a0 = res_tag, a1 = err)
 * ---------------------------------------------------------------------------- */
.section .text.itty_arith_shr_u, "ax", @progbits
.global itty_arith_shr_u
.type   itty_arith_shr_u, @function
itty_arith_shr_u:
    srai    t0, a1, 1
    li      t1, 31
    bgeu    t0, t1, .Lshru_err
    srl     a0, a0, t0
    andi    a0, a0, -2
    li      a1, ITTY_ERR_OK
    ret
.Lshru_err:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.size itty_arith_shr_u, . - itty_arith_shr_u
