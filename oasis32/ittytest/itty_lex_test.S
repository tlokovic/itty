/*
 * ============================================================================
 * Stage 2a Unit Tests — CP437 Pull-Based Lexer (`itty_lex_test.S`)
 * ============================================================================
 */

#include "itty_val.h"
#include "itty_bc.h"
#include "test_harness.h"

.section .bss.itty_lex_test, "aw", @nobits
.balign 16
lex_test_ctx:
    .space  ITTY_LEX_CTX_SIZE
lex_test_tok:
    .space  ITTY_TOK_SIZE
TEST_GUARDED_BUF lex_test_strbuf, 32

/* Helper: _lex_expect_err(a0 = src_ptr, a1 = src_end, a2 = exp_err, a3 = lbl) */
.section .text.test_itty_lex_unit, "ax", @progbits
.type   _lex_expect_err, @function
_lex_expect_err:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    mv      s0, a2                  /* exp_err */
    mv      s1, a3                  /* label */

    sub     a2, a1, a0              /* src_len = src_end - src_ptr */
    mv      a1, a0                  /* src_ptr */
    la      a0, lex_test_ctx
    la      a3, lex_test_strbuf
    li      a4, 32
    TEST_CALL itty_lex_init

    la      a0, lex_test_ctx
    la      a1, lex_test_tok
    TEST_CALL itty_lex_next
    beq     a0, s0, .Lee_ok
    mv      a1, a0
    mv      a2, s0
    mv      a0, s1
    j       test_fail
.Lee_ok:
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _lex_expect_err, . - _lex_expect_err

.global test_itty_lex_unit
.type   test_itty_lex_unit, @function
test_itty_lex_unit:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)

    la      a0, lex_test_strbuf
    li      a1, 32
    call    test_canary_init

    la      s0, lex_test_ctx
    la      s1, lex_test_tok

    /* 1. Keywords, punctuation, IDs, comments, and (line, col) tracking */
    mv      a0, s0
    la      a1, src_tokens
    la      a2, src_tokens_end
    sub     a2, a2, a1
    la      a3, lex_test_strbuf
    li      a4, 32
    TEST_CALL itty_lex_init

    /* "imp" at 1:1 */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    TEST_ASSERT_EQ_IMM a0, ITTY_ERR_OK, lbl_t1_ok
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_KW_IMP, lbl_t1_kw
    lw      t0, ITTY_TOK_OFF_LINE(s1); TEST_ASSERT_EQ_IMM t0, 1, lbl_t1_ln
    lw      t0, ITTY_TOK_OFF_COL(s1);  TEST_ASSERT_EQ_IMM t0, 1, lbl_t1_col

    /* "fun" */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_KW_FUN, lbl_kw_fun
    /* "var" */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_KW_VAR, lbl_kw_var
    /* "ret" */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_KW_RET, lbl_kw_ret
    /* "if" */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_KW_IF, lbl_kw_if
    /* "else" */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_KW_ELSE, lbl_kw_else
    /* "while" */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_KW_WHILE, lbl_kw_while
    /* "true" */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_KW_TRUE, lbl_kw_true
    /* "false" */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_KW_FALSE, lbl_kw_false
    /* "null" */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_KW_NULL, lbl_kw_null
    /* "break" */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_KW_BREAK, lbl_kw_break
    /* "continue" */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_KW_CONTINUE, lbl_kw_continue
    /* "for" */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_KW_FOR, lbl_kw_for
    /* "in" */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_KW_IN, lbl_kw_in
    /* "by" */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_KW_BY, lbl_kw_by
    /* ".." */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_DOTDOT, lbl_dotdot

    /* Punctuation: ( ) { } , ; = on line 2 after comment */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_LPAREN, lbl_lp
    lw      t0, ITTY_TOK_OFF_LINE(s1); TEST_ASSERT_EQ_IMM t0, 2, lbl_lp_ln
    lw      t0, ITTY_TOK_OFF_COL(s1);  TEST_ASSERT_EQ_IMM t0, 3, lbl_lp_col
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_RPAREN, lbl_rp
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_LCURLY, lbl_lc
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_RCURLY, lbl_rc
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_COMMA, lbl_cm
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_DOT, lbl_dot
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_SEMI, lbl_sm
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_EQUAL, lbl_eq

    /* Prefix-of-keyword IDs: "ifx" (len 3), "_var" (len 4), "while1" (len 6) */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_ID, lbl_id1
    lw      t0, ITTY_TOK_OFF_LEN(s1);  TEST_ASSERT_EQ_IMM t0, 3, lbl_id1_len
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_ID, lbl_id2
    lw      t0, ITTY_TOK_OFF_LEN(s1);  TEST_ASSERT_EQ_IMM t0, 4, lbl_id2_len
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_ID, lbl_id3
    lw      t0, ITTY_TOK_OFF_LEN(s1);  TEST_ASSERT_EQ_IMM t0, 6, lbl_id3_len

    /* EOF */
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_EOF, lbl_eof1

    /* 2. Unsigned integer edge values: 0, 007, 1073741823, 1073741824 (len=1) */
    mv      a0, s0
    la      a1, src_ints
    la      a2, src_ints_end
    sub     a2, a2, a1
    la      a3, lex_test_strbuf
    li      a4, 32
    TEST_CALL itty_lex_init

    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_VAL(s1); TEST_ASSERT_EQ_IMM t0, 0, lbl_i_0
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_VAL(s1); TEST_ASSERT_EQ_IMM t0, (7 << 1), lbl_i_007
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_VAL(s1); TEST_ASSERT_EQ_IMM t0, ITTY_FIX_MAX, lbl_i_max
    lw      t0, ITTY_TOK_OFF_LEN(s1); TEST_ASSERT_EQ_IMM t0, 0, lbl_i_n0
    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    lw      t0, ITTY_TOK_OFF_VAL(s1); TEST_ASSERT_EQ_IMM t0, ITTY_FIX_MIN, lbl_i_min
    lw      t0, ITTY_TOK_OFF_LEN(s1); TEST_ASSERT_EQ_IMM t0, 1, lbl_i_n007

    /* 3. String escapes + embedded \x00 + high CP437 bytes */
    mv      a0, s0
    la      a1, src_str_esc
    la      a2, src_str_esc_end
    sub     a2, a2, a1
    la      a3, lex_test_strbuf
    li      a4, 32
    TEST_CALL itty_lex_init

    mv      a0, s0; mv a1, s1; TEST_CALL itty_lex_next
    TEST_ASSERT_EQ_IMM a0, ITTY_ERR_OK, lbl_str_ok
    lw      t0, ITTY_TOK_OFF_KIND(s1); TEST_ASSERT_EQ_IMM t0, TOK_STR, lbl_str_kind
    lw      t0, ITTY_TOK_OFF_LEN(s1);  TEST_ASSERT_EQ_IMM t0, 12, lbl_str_len
    lw      t1, ITTY_TOK_OFF_VAL(s1)
    lbu     t0,  0(t1); TEST_ASSERT_EQ_IMM t0, 0x22, lbl_sb0
    lbu     t0,  1(t1); TEST_ASSERT_EQ_IMM t0, 0x5C, lbl_sb1
    lbu     t0,  2(t1); TEST_ASSERT_EQ_IMM t0, 0x0A, lbl_sb2
    lbu     t0,  3(t1); TEST_ASSERT_EQ_IMM t0, 0x0D, lbl_sb3
    lbu     t0,  4(t1); TEST_ASSERT_EQ_IMM t0, 0x09, lbl_sb4
    lbu     t0,  5(t1); TEST_ASSERT_EQ_IMM t0, 0x08, lbl_sb5
    lbu     t0,  6(t1); TEST_ASSERT_EQ_IMM t0, 0x00, lbl_sb6
    lbu     t0,  7(t1); TEST_ASSERT_EQ_IMM t0, 0x0A, lbl_sb7
    lbu     t0,  8(t1); TEST_ASSERT_EQ_IMM t0, 0x7F, lbl_sb8
    lbu     t0,  9(t1); TEST_ASSERT_EQ_IMM t0, 0x80, lbl_sb9
    lbu     t0, 10(t1); TEST_ASSERT_EQ_IMM t0, 0xAB, lbl_sb10
    lbu     t0, 11(t1); TEST_ASSERT_EQ_IMM t0, 0xFF, lbl_sb11

    /* 4. Error cases (ERR_LEX & ERR_RESOURCE) */
    la a0, err_int_pos;    la a1, err_int_pos_end;    li a2, ITTY_ERR_LEX;      la a3, lbl_e_ipos;   call _lex_expect_err
    la a0, err_int_neg;    la a1, err_int_neg_end;    li a2, ITTY_ERR_LEX;      la a3, lbl_e_ineg;   call _lex_expect_err
    la a0, err_int_huge;   la a1, err_int_huge_end;   li a2, ITTY_ERR_LEX;      la a3, lbl_e_ihuge;  call _lex_expect_err
    la a0, err_minus_sp;   la a1, err_minus_sp_end;   li a2, ITTY_ERR_LEX;      la a3, lbl_e_msp;    call _lex_expect_err
    la a0, err_minus_id;   la a1, err_minus_id_end;   li a2, ITTY_ERR_LEX;      la a3, lbl_e_mid;    call _lex_expect_err
    la a0, err_esc_0;      la a1, err_esc_0_end;      li a2, ITTY_ERR_LEX;      la a3, lbl_e_e0;     call _lex_expect_err
    la a0, err_esc_X;      la a1, err_esc_X_end;      li a2, ITTY_ERR_LEX;      la a3, lbl_e_eX;     call _lex_expect_err
    la a0, err_esc_short;  la a1, err_esc_short_end;  li a2, ITTY_ERR_LEX;      la a3, lbl_e_eshort; call _lex_expect_err
    la a0, err_esc_badhex; la a1, err_esc_badhex_end; li a2, ITTY_ERR_LEX;      la a3, lbl_e_ehex;   call _lex_expect_err
    la a0, err_str_lf;     la a1, err_str_lf_end;     li a2, ITTY_ERR_LEX;      la a3, lbl_e_slf;    call _lex_expect_err
    la a0, err_str_unterm; la a1, err_str_unterm_end; li a2, ITTY_ERR_LEX;      la a3, lbl_e_sunt;   call _lex_expect_err
    la a0, err_slash;      la a1, err_slash_end;      li a2, ITTY_ERR_LEX;      la a3, lbl_e_slash;  call _lex_expect_err
    la a0, err_plus;       la a1, err_plus_end;       li a2, ITTY_ERR_LEX;      la a3, lbl_e_plus;   call _lex_expect_err
    la a0, err_high_byte;  la a1, err_high_byte_end;  li a2, ITTY_ERR_LEX;      la a3, lbl_e_hi;     call _lex_expect_err
    la a0, err_str_oom;    la a1, err_str_oom_end;    li a2, ITTY_ERR_RESOURCE; la a3, lbl_e_soom;   call _lex_expect_err

    /* Verify decode buffer canaries untouched */
    la      a0, lex_test_strbuf
    li      a1, 32
    la      a2, lbl_lex_canary
    call    test_canary_check

    la      a0, lbl_lex_suite
    call    test_pass

    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size test_itty_lex_unit, . - test_itty_lex_unit

.section .rodata
src_tokens:
    .ascii "imp fun var ret if else while true false null break continue for in by .. // comment \x80\xff\n  (){},.;= ifx _var while1"
src_tokens_end:

src_ints:
    .ascii "0 007 1073741823 1073741824"
src_ints_end:

src_str_esc:
    .ascii "\"\\\"\\\\\\n\\r\\t\\b\\x00\\x0a\\x7f\\x80\\xaB\\xFf\""
src_str_esc_end:

err_int_pos:    .ascii "1073741825"
err_int_pos_end:
err_int_neg:    .ascii "2147483648"
err_int_neg_end:
err_int_huge:   .ascii "99999999999999999999"
err_int_huge_end:
err_minus_sp:   .ascii "& 1"
err_minus_sp_end:
err_minus_id:   .ascii "| x"
err_minus_id_end:
err_esc_0:      .ascii "\"\\0\""
err_esc_0_end:
err_esc_X:      .ascii "\"\\X41\""
err_esc_X_end:
err_esc_short:  .ascii "\"\\x4\""
err_esc_short_end:
err_esc_badhex: .ascii "\"\\xGG\""
err_esc_badhex_end:
err_str_lf:     .ascii "\"a\nb\""
err_str_lf_end:
err_str_unterm: .ascii "\"abc"
err_str_unterm_end:
err_slash:      .ascii "@"
err_slash_end:
err_plus:       .ascii "^"
err_plus_end:
err_high_byte:  .byte 0x80
err_high_byte_end:
err_str_oom:    .ascii "\"012345678901234567890123456789012\""  /* 33 bytes > 32 cap */
err_str_oom_end:

lbl_lex_suite:  .asciz "itty_lex"
lbl_t1_ok:      .asciz "lex_t1_ok"
lbl_t1_kw:      .asciz "lex_t1_kw"
lbl_t1_ln:      .asciz "lex_t1_ln"
lbl_t1_col:     .asciz "lex_t1_col"
lbl_kw_fun:     .asciz "lex_kw_fun"
lbl_kw_var:     .asciz "lex_kw_var"
lbl_kw_ret:     .asciz "lex_kw_ret"
lbl_kw_if:      .asciz "lex_kw_if"
lbl_kw_else:    .asciz "lex_kw_else"
lbl_kw_while:   .asciz "lex_kw_while"
lbl_kw_true:    .asciz "lex_kw_true"
lbl_kw_false:   .asciz "lex_kw_false"
lbl_kw_null:    .asciz "lex_kw_null"
lbl_kw_break:   .asciz "lex_kw_break"
lbl_kw_continue:.asciz "lex_kw_continue"
lbl_kw_for:     .asciz "lex_kw_for"
lbl_kw_in:      .asciz "lex_kw_in"
lbl_kw_by:      .asciz "lex_kw_by"
lbl_dotdot:     .asciz "lex_dotdot"
lbl_lp:         .asciz "lex_lp"
lbl_lp_ln:      .asciz "lex_lp_ln"
lbl_lp_col:     .asciz "lex_lp_col"
lbl_rp:         .asciz "lex_rp"
lbl_lc:         .asciz "lex_lc"
lbl_rc:         .asciz "lex_rc"
lbl_cm:         .asciz "lex_cm"
lbl_dot:        .asciz "lex_dot"
lbl_sm:         .asciz "lex_sm"
lbl_eq:         .asciz "lex_eq"
lbl_id1:        .asciz "lex_id1"
lbl_id1_len:    .asciz "lex_id1_len"
lbl_id2:        .asciz "lex_id2"
lbl_id2_len:    .asciz "lex_id2_len"
lbl_id3:        .asciz "lex_id3"
lbl_id3_len:    .asciz "lex_id3_len"
lbl_eof1:       .asciz "lex_eof1"
lbl_i_0:        .asciz "lex_i_0"
lbl_i_n0:       .asciz "lex_i_n0"
lbl_i_007:      .asciz "lex_i_007"
lbl_i_n007:     .asciz "lex_i_n007"
lbl_i_max:      .asciz "lex_i_max"
lbl_i_min:      .asciz "lex_i_min"
lbl_str_ok:     .asciz "lex_str_ok"
lbl_str_kind:   .asciz "lex_str_kind"
lbl_str_len:    .asciz "lex_str_len"
lbl_sb0:        .asciz "lex_sb0"
lbl_sb1:        .asciz "lex_sb1"
lbl_sb2:        .asciz "lex_sb2"
lbl_sb3:        .asciz "lex_sb3"
lbl_sb4:        .asciz "lex_sb4"
lbl_sb5:        .asciz "lex_sb5"
lbl_sb6:        .asciz "lex_sb6"
lbl_sb7:        .asciz "lex_sb7"
lbl_sb8:        .asciz "lex_sb8"
lbl_sb9:        .asciz "lex_sb9"
lbl_sb10:       .asciz "lex_sb10"
lbl_sb11:       .asciz "lex_sb11"
lbl_e_ipos:     .asciz "lex_e_ipos"
lbl_e_ineg:     .asciz "lex_e_ineg"
lbl_e_ihuge:    .asciz "lex_e_ihuge"
lbl_e_msp:      .asciz "lex_e_msp"
lbl_e_mid:      .asciz "lex_e_mid"
lbl_e_e0:       .asciz "lex_e_e0"
lbl_e_eX:       .asciz "lex_e_eX"
lbl_e_eshort:   .asciz "lex_e_eshort"
lbl_e_ehex:     .asciz "lex_e_ehex"
lbl_e_slf:      .asciz "lex_e_slf"
lbl_e_sunt:     .asciz "lex_e_sunt"
lbl_e_slash:    .asciz "lex_e_slash"
lbl_e_plus:     .asciz "lex_e_plus"
lbl_e_hi:       .asciz "lex_e_hi"
lbl_e_soom:     .asciz "lex_e_soom"
lbl_lex_canary: .asciz "lex_strbuf_canary"
