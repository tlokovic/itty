/*
 * ============================================================================
 * Stage 1 Unit Tests — Pure 31-Bit Tagged Arithmetic (`itty_arith_test.S`)
 * ============================================================================
 */

#include "itty_val.h"
#include "test_harness.h"

.section .text.test_itty_arith_unit, "ax", @progbits
.global test_itty_arith_unit
.type   test_itty_arith_unit, @function
test_itty_arith_unit:
    addi    sp, sp, -16
    sw      ra, 12(sp)

    /* --- add --- */
    li      a0, (10 << 1)
    li      a1, (32 << 1)
    TEST_CALL itty_arith_add
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_add_ok
    TEST_ASSERT_EQ_IMM a0, (42 << 1), lbl_add_val

    li      a0, ITTY_FIX_MAX
    li      a1, ITTY_FIX_ONE
    TEST_CALL itty_arith_add
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_add_ovf_pos

    li      a0, ITTY_FIX_MIN
    li      a1, ITTY_FIX_NEG_ONE
    TEST_CALL itty_arith_add
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_add_ovf_neg

    /* --- sub --- */
    li      a0, (10 << 1)
    li      a1, (17 << 1)
    TEST_CALL itty_arith_sub
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_sub_ok
    TEST_ASSERT_EQ_IMM a0, ((-7) << 1), lbl_sub_val

    li      a0, ITTY_FIX_MIN
    li      a1, ITTY_FIX_ONE
    TEST_CALL itty_arith_sub
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_sub_ovf_neg

    li      a0, ITTY_FIX_MAX
    li      a1, ITTY_FIX_NEG_ONE
    TEST_CALL itty_arith_sub
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_sub_ovf_pos

    /* --- neg --- */
    li      a0, (42 << 1)
    TEST_CALL itty_arith_neg
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_neg_ok
    TEST_ASSERT_EQ_IMM a0, ((-42) << 1), lbl_neg_val

    li      a0, ITTY_FIX_MIN
    TEST_CALL itty_arith_neg
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_neg_min

    /* --- mul --- */
    li      a0, (32768 << 1)
    li      a1, ((-32768) << 1)
    TEST_CALL itty_arith_mul
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_mul_min_ok
    TEST_ASSERT_EQ_IMM a0, ITTY_FIX_MIN, lbl_mul_min_val

    li      a0, (32768 << 1)
    li      a1, (32768 << 1)
    TEST_CALL itty_arith_mul
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_mul_ovf1

    li      a0, ITTY_FIX_MIN
    li      a1, ITTY_FIX_NEG_ONE
    TEST_CALL itty_arith_mul
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_mul_ovf2

    /* --- div & mod (truncation toward zero) --- */
    li      a0, ((-7) << 1)
    li      a1, (2 << 1)
    TEST_CALL itty_arith_div
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_div_ok
    TEST_ASSERT_EQ_IMM a0, ((-3) << 1), lbl_div_neg_pos

    li      a0, ((-7) << 1)
    li      a1, (2 << 1)
    TEST_CALL itty_arith_mod
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_mod_ok
    TEST_ASSERT_EQ_IMM a0, ((-1) << 1), lbl_mod_neg_pos

    li      a0, (7 << 1)
    li      a1, ((-2) << 1)
    TEST_CALL itty_arith_mod
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_mod_pos_neg_ok
    TEST_ASSERT_EQ_IMM a0, (1 << 1), lbl_mod_pos_neg

    li      a0, ITTY_FIX_MIN
    li      a1, ITTY_FIX_NEG_ONE
    TEST_CALL itty_arith_div
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_div_min_neg1

    li      a0, ITTY_FIX_MIN
    li      a1, ITTY_FIX_NEG_ONE
    TEST_CALL itty_arith_mod
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_mod_min_neg1_ok
    TEST_ASSERT_EQ_IMM a0, 0, lbl_mod_min_neg1_val

    li      a0, (1 << 1)
    li      a1, 0
    TEST_CALL itty_arith_div
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_div_zero

    li      a0, (1 << 1)
    li      a1, 0
    TEST_CALL itty_arith_mod
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_mod_zero

    /* --- muldiv (64-bit intermediate) --- */
    li      a0, ITTY_FIX_MAX
    li      a1, (2 << 1)
    li      a2, (2 << 1)
    TEST_CALL itty_arith_muldiv
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_md1_ok
    TEST_ASSERT_EQ_IMM a0, ITTY_FIX_MAX, lbl_md1_val

    li      a0, ITTY_FIX_MIN
    li      a1, ITTY_FIX_MIN
    li      a2, ITTY_FIX_MIN
    TEST_CALL itty_arith_muldiv
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_md2_ok
    TEST_ASSERT_EQ_IMM a0, ITTY_FIX_MIN, lbl_md2_val

    li      a0, ((-7) << 1)
    li      a1, (3 << 1)
    li      a2, (2 << 1)
    TEST_CALL itty_arith_muldiv
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_md3_ok
    TEST_ASSERT_EQ_IMM a0, ((-10) << 1), lbl_md3_val

    li      a0, 0
    li      a1, (5 << 1)
    li      a2, ((-3) << 1)
    TEST_CALL itty_arith_muldiv
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_md_zero_ok
    TEST_ASSERT_EQ_IMM a0, 0, lbl_md_zero_val

    li      a0, ITTY_FIX_MIN
    li      a1, ITTY_FIX_NEG_ONE
    li      a2, ITTY_FIX_ONE
    TEST_CALL itty_arith_muldiv
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_md_ovf

    li      a0, ITTY_FIX_ONE
    li      a1, ITTY_FIX_ONE
    li      a2, 0
    TEST_CALL itty_arith_muldiv
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_md_div0

    /* --- shifts (0..30) --- */
    li      a0, ITTY_FIX_ONE
    li      a1, (30 << 1)
    TEST_CALL itty_arith_shl
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_shl30_ok
    TEST_ASSERT_EQ_IMM a0, ITTY_FIX_MIN, lbl_shl30_val

    li      a0, ITTY_FIX_ONE
    li      a1, (31 << 1)
    TEST_CALL itty_arith_shl
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_shl31_err

    li      a0, ITTY_FIX_ONE
    li      a1, ITTY_FIX_NEG_ONE
    TEST_CALL itty_arith_shl
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_shl_neg_err

    li      a0, ITTY_FIX_MIN
    li      a1, (30 << 1)
    TEST_CALL itty_arith_shr_s
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_shrs30_ok
    TEST_ASSERT_EQ_IMM a0, ITTY_FIX_NEG_ONE, lbl_shrs30_val

    li      a0, ITTY_FIX_MIN
    li      a1, (30 << 1)
    TEST_CALL itty_arith_shr_u
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_shru30_ok
    TEST_ASSERT_EQ_IMM a0, ITTY_FIX_ONE, lbl_shru30_val

    li      a0, ITTY_FIX_NEG_ONE
    li      a1, ITTY_FIX_ONE
    TEST_CALL itty_arith_shr_u
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_shru_neg1_ok
    TEST_ASSERT_EQ_IMM a0, ITTY_FIX_MAX, lbl_shru_neg1_val

    li      a0, ITTY_FIX_NEG_ONE
    li      a1, 0
    TEST_CALL itty_arith_shr_u
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_shru_0_ok
    TEST_ASSERT_EQ_IMM a0, ITTY_FIX_NEG_ONE, lbl_shru_0_val

    la      a0, lbl_arith_suite
    call    test_pass

    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size test_itty_arith_unit, . - test_itty_arith_unit

.section .rodata
lbl_arith_suite:        .asciz "itty_arith"
lbl_add_ok:             .asciz "add_ok"
lbl_add_val:            .asciz "add_val"
lbl_add_ovf_pos:        .asciz "add_ovf_pos"
lbl_add_ovf_neg:        .asciz "add_ovf_neg"
lbl_sub_ok:             .asciz "sub_ok"
lbl_sub_val:            .asciz "sub_val"
lbl_sub_ovf_neg:        .asciz "sub_ovf_neg"
lbl_sub_ovf_pos:        .asciz "sub_ovf_pos"
lbl_neg_ok:             .asciz "neg_ok"
lbl_neg_val:            .asciz "neg_val"
lbl_neg_min:            .asciz "neg_min"
lbl_mul_min_ok:         .asciz "mul_min_ok"
lbl_mul_min_val:        .asciz "mul_min_val"
lbl_mul_ovf1:           .asciz "mul_ovf1"
lbl_mul_ovf2:           .asciz "mul_ovf2"
lbl_div_ok:             .asciz "div_ok"
lbl_div_neg_pos:        .asciz "div_neg_pos"
lbl_mod_ok:             .asciz "mod_ok"
lbl_mod_neg_pos:        .asciz "mod_neg_pos"
lbl_mod_pos_neg_ok:     .asciz "mod_pos_neg_ok"
lbl_mod_pos_neg:        .asciz "mod_pos_neg"
lbl_div_min_neg1:       .asciz "div_min_neg1"
lbl_mod_min_neg1_ok:    .asciz "mod_min_neg1_ok"
lbl_mod_min_neg1_val:   .asciz "mod_min_neg1_val"
lbl_div_zero:           .asciz "div_zero"
lbl_mod_zero:           .asciz "mod_zero"
lbl_md1_ok:             .asciz "md1_ok"
lbl_md1_val:            .asciz "md1_val"
lbl_md2_ok:             .asciz "md2_ok"
lbl_md2_val:            .asciz "md2_val"
lbl_md3_ok:             .asciz "md3_ok"
lbl_md3_val:            .asciz "md3_val"
lbl_md_zero_ok:         .asciz "md_zero_ok"
lbl_md_zero_val:        .asciz "md_zero_val"
lbl_md_ovf:             .asciz "md_ovf"
lbl_md_div0:            .asciz "md_div0"
lbl_shl30_ok:           .asciz "shl30_ok"
lbl_shl30_val:          .asciz "shl30_val"
lbl_shl31_err:          .asciz "shl31_err"
lbl_shl_neg_err:        .asciz "shl_neg_err"
lbl_shrs30_ok:          .asciz "shrs30_ok"
lbl_shrs30_val:         .asciz "shrs30_val"
lbl_shru30_ok:          .asciz "shru30_ok"
lbl_shru30_val:         .asciz "shru30_val"
lbl_shru_neg1_ok:       .asciz "shru_neg1_ok"
lbl_shru_neg1_val:      .asciz "shru_neg1_val"
lbl_shru_0_ok:          .asciz "shru_0_ok"
lbl_shru_0_val:         .asciz "shru_0_val"
