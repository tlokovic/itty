/*
 * ============================================================================
 * Itty Compiler — Pull-Based CP437 Lexer (`itty_lex.S`)
 * ============================================================================
 * Zero token-array allocation: `itty_lex_next` scans one token on demand into
 * a caller-provided `itty_tok` struct (using a caller-provided decode buffer
 * for string literals and zero-copy slices into `src` for identifiers).
 *
 * Reference: README.md §Grammar, oasis32/README.md §5.1, core/include/itty_bc.h
 * ============================================================================
 */

#include "itty_val.h"
#include "itty_bc.h"

/* ----------------------------------------------------------------------------
 * itty_lex_init(a0 = lex_ctx, a1 = src_ptr, a2 = src_len,
 *               a3 = str_buf, a4 = str_cap)
 * ---------------------------------------------------------------------------- */
.section .text.itty_lex_init, "ax", @progbits
.global itty_lex_init
.type   itty_lex_init, @function
itty_lex_init:
    sw      a1, ITTY_LEX_OFF_SRC_PTR(a0)
    add     t0, a1, a2
    sw      t0, ITTY_LEX_OFF_SRC_END(a0)
    sw      a1, ITTY_LEX_OFF_CUR_PTR(a0)
    li      t0, 1
    sw      t0, ITTY_LEX_OFF_LINE(a0)
    sw      t0, ITTY_LEX_OFF_COL(a0)
    sw      a3, ITTY_LEX_OFF_STR_BUF(a0)
    sw      a4, ITTY_LEX_OFF_STR_CAP(a0)
    ret
.size itty_lex_init, . - itty_lex_init


/* ----------------------------------------------------------------------------
 * Internal leaf helpers for `itty_lex_next`
 * ---------------------------------------------------------------------------- */
.section .text.itty_lex_next, "ax", @progbits

/* _lex_hex_val(a0 = byte) -> a0 = 0..15 or -1 (clobbers t5) */
.type   _lex_hex_val, @function
_lex_hex_val:
    addi    t5, a0, -'0'
    li      a0, 10
    bltu    t5, a0, .Lhv_ok
    addi    t5, t5, ('0' - 'A')
    li      a0, 6
    bltu    t5, a0, .Lhv_hex
    addi    t5, t5, ('A' - 'a')
    bltu    t5, a0, .Lhv_hex
    li      a0, -1
    ret
.Lhv_hex:
    addi    t5, t5, 10
.Lhv_ok:
    mv      a0, t5
    ret
.size _lex_hex_val, . - _lex_hex_val

/* _lex_is_letter(a0 = byte) -> a0 = 1 if A-Z, a-z, or '_', else 0 (clobbers t5) */
.type   _lex_is_letter, @function
_lex_is_letter:
    li      t5, '_'
    beq     a0, t5, .Lil_yes
    addi    t5, a0, -'A'
    li      a0, 26
    bltu    t5, a0, .Lil_yes
    addi    t5, t5, ('A' - 'a')
    bltu    t5, a0, .Lil_yes
    li      a0, 0
    ret
.Lil_yes:
    li      a0, 1
    ret
.size _lex_is_letter, . - _lex_is_letter


/* ----------------------------------------------------------------------------
 * itty_lex_next(a0 = lex_ctx, a1 = out_tok)
 *   -> a0 = ITTY_ERR_OK | ITTY_ERR_LEX | ITTY_ERR_RESOURCE
 * ---------------------------------------------------------------------------- */
.global itty_lex_next
.type   itty_lex_next, @function
itty_lex_next:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    sw      s4,  8(sp)
    sw      s5,  4(sp)

    mv      s0, a0                          /* lex_ctx */
    mv      s1, a1                          /* out_tok */
    lw      s2, ITTY_LEX_OFF_CUR_PTR(s0)    /* cur_ptr */
    lw      s3, ITTY_LEX_OFF_SRC_END(s0)    /* src_end */
    lw      s4, ITTY_LEX_OFF_LINE(s0)       /* line */
    lw      s5, ITTY_LEX_OFF_COL(s0)        /* col */

    /* --- 1. Skip whitespace and // line comments --- */
.Llex_skip:
    bgeu    s2, s3, .Llex_eof
    lbu     t0, 0(s2)

    li      t1, 0x20                        /* SPACE */
    beq     t0, t1, .Llex_ws
    li      t1, 0x09                        /* TAB */
    beq     t0, t1, .Llex_ws
    li      t1, 0x0D                        /* CR */
    beq     t0, t1, .Llex_ws
    li      t1, 0x0A                        /* LF */
    beq     t0, t1, .Llex_lf
    li      t1, 0x2F                        /* '/' */
    beq     t0, t1, .Llex_slash
    j       .Llex_token

.Llex_ws:
    addi    s2, s2, 1
    addi    s5, s5, 1
    j       .Llex_skip

.Llex_lf:
    addi    s2, s2, 1
    addi    s4, s4, 1
    li      s5, 1
    j       .Llex_skip

.Llex_slash:
    addi    t1, s2, 1
    bgeu    t1, s3, .Llex_div_tok
    lbu     t2, 0(t1)
    li      t3, 0x2F
    bne     t2, t3, .Llex_div_tok           /* '/' division operator */
    addi    s2, s2, 2
    addi    s5, s5, 2
.Llex_cmt_loop:
    bgeu    s2, s3, .Llex_eof
    lbu     t0, 0(s2)
    li      t1, 0x0A
    beq     t0, t1, .Llex_skip              /* let .Llex_lf handle LF */
    addi    s2, s2, 1
    addi    s5, s5, 1
    j       .Llex_cmt_loop

.Llex_div_tok:
    sw      s4, ITTY_TOK_OFF_LINE(s1)
    sw      s5, ITTY_TOK_OFF_COL(s1)
    sw      zero, ITTY_TOK_OFF_VAL(s1)
    sw      zero, ITTY_TOK_OFF_LEN(s1)
    li      t2, TOK_SLASH
    j       .Llex_punct

.Llex_eof:
    li      t0, TOK_EOF
    sw      t0, ITTY_TOK_OFF_KIND(s1)
    sw      zero, ITTY_TOK_OFF_VAL(s1)
    sw      zero, ITTY_TOK_OFF_LEN(s1)
    sw      s4, ITTY_TOK_OFF_LINE(s1)
    sw      s5, ITTY_TOK_OFF_COL(s1)
    j       .Llex_ok

    /* --- 2. Printable ASCII check (0x21..0x7E) --- */
.Llex_token:
    li      t1, 0x21
    bltu    t0, t1, .Llex_err
    li      t1, 0x7E
    bgtu    t0, t1, .Llex_err

    /* Pre-fill token start position & clear val/len */
    sw      s4, ITTY_TOK_OFF_LINE(s1)
    sw      s5, ITTY_TOK_OFF_COL(s1)
    sw      zero, ITTY_TOK_OFF_VAL(s1)
    sw      zero, ITTY_TOK_OFF_LEN(s1)

    /* --- 3. Single-character punctuation & operators --- */
    li      t1, '('; li t2, TOK_LPAREN;  beq t0, t1, .Llex_punct
    li      t1, ')'; li t2, TOK_RPAREN;  beq t0, t1, .Llex_punct
    li      t1, '['; li t2, TOK_LBRACK;  beq t0, t1, .Llex_punct
    li      t1, ']'; li t2, TOK_RBRACK;  beq t0, t1, .Llex_punct
    li      t1, '{'; li t2, TOK_LCURLY;  beq t0, t1, .Llex_punct
    li      t1, '}'; li t2, TOK_RCURLY;  beq t0, t1, .Llex_punct
    li      t1, ','; li t2, TOK_COMMA;   beq t0, t1, .Llex_punct
    li      t1, ';'; li t2, TOK_SEMI;    beq t0, t1, .Llex_punct
    li      t1, '+'; li t2, TOK_PLUS;    beq t0, t1, .Llex_punct
    li      t1, '-'; li t2, TOK_MINUS;   beq t0, t1, .Llex_punct
    li      t1, '*'; li t2, TOK_STAR;    beq t0, t1, .Llex_punct
    li      t1, '%'; li t2, TOK_PERCENT; beq t0, t1, .Llex_punct

    /* --- 3b. Two-char / ambiguous operators: ../., ==/=, !=/!, <=/<, >=/>, &&, || --- */
    li      t1, '.'; beq t0, t1, .Llex_op_dot
    li      t1, '='; beq t0, t1, .Llex_op_eq
    li      t1, '!'; beq t0, t1, .Llex_op_bang
    li      t1, '<'; beq t0, t1, .Llex_op_lt
    li      t1, '>'; beq t0, t1, .Llex_op_gt
    li      t1, '&'; beq t0, t1, .Llex_op_amp
    li      t1, '|'; beq t0, t1, .Llex_op_pipe

    /* --- 4. String literal --- */
    li      t1, 0x22                        /* '"' */
    beq     t0, t1, .Llex_str

    /* --- 5. Unsigned integer literal ('0'..'9') --- */
    addi    t1, t0, -'0'
    li      t2, 10
    bltu    t1, t2, .Llex_int_pos

    /* --- 6. Identifier or keyword --- */
    mv      a0, t0
    call    _lex_is_letter
    bnez    a0, .Llex_id
    j       .Llex_err

.Llex_op_dot:
    li      t2, TOK_DOT
    li      t3, TOK_DOTDOT
    li      t4, '.'
    j       .Llex_opt_2ch
.Llex_op_eq:
    li      t2, TOK_EQUAL
    li      t3, TOK_EQEQ
    li      t4, '='
    j       .Llex_opt_2ch
.Llex_op_bang:
    li      t2, TOK_BANG
    li      t3, TOK_NEQ
    li      t4, '='
    j       .Llex_opt_2ch
.Llex_op_lt:
    li      t2, TOK_LT
    li      t3, TOK_LE
    li      t4, '='
    j       .Llex_opt_2ch
.Llex_op_gt:
    li      t2, TOK_GT
    li      t3, TOK_GE
    li      t4, '='
.Llex_opt_2ch:
    addi    t1, s2, 1
    bgeu    t1, s3, .Llex_punct
    lbu     t5, 0(t1)
    bne     t5, t4, .Llex_punct
    sw      t3, ITTY_TOK_OFF_KIND(s1)
    addi    s2, s2, 2
    addi    s5, s5, 2
    j       .Llex_ok

.Llex_op_amp:
    li      t3, TOK_ANDAND
    li      t4, '&'
    j       .Llex_req_2ch
.Llex_op_pipe:
    li      t3, TOK_OROR
    li      t4, '|'
.Llex_req_2ch:
    addi    t1, s2, 1
    bgeu    t1, s3, .Llex_err
    lbu     t5, 0(t1)
    bne     t5, t4, .Llex_err
    sw      t3, ITTY_TOK_OFF_KIND(s1)
    addi    s2, s2, 2
    addi    s5, s5, 2
    j       .Llex_ok

.Llex_punct:
    sw      t2, ITTY_TOK_OFF_KIND(s1)
    addi    s2, s2, 1
    addi    s5, s5, 1
    j       .Llex_ok

    /* --- String literal body --- */
.Llex_str:
    addi    s2, s2, 1                       /* skip opening '"' */
    addi    s5, s5, 1
    lw      t1, ITTY_LEX_OFF_STR_BUF(s0)    /* dst */
    lw      t2, ITTY_LEX_OFF_STR_CAP(s0)    /* cap */
    li      t3, 0                           /* out_len */

.Llex_str_loop:
    bgeu    s2, s3, .Llex_err               /* unterminated string */
    lbu     t0, 0(s2)
    li      t4, 0x22                        /* closing '"' */
    beq     t0, t4, .Llex_str_done
    li      t4, 0x0A                        /* LF forbidden */
    beq     t0, t4, .Llex_err
    li      t4, 0x0D                        /* CR forbidden */
    beq     t0, t4, .Llex_err
    li      t4, 0x5C                        /* '\' */
    beq     t0, t4, .Llex_str_esc

    /* Ordinary byte */
    addi    s2, s2, 1
    addi    s5, s5, 1
    j       .Llex_str_emit

.Llex_str_esc:
    addi    s2, s2, 1
    addi    s5, s5, 1
    bgeu    s2, s3, .Llex_err               /* unterminated escape */
    lbu     t4, 0(s2)
    li      t0, 0x22
    beq     t4, t0, .Llex_esc_1
    li      t0, 0x5C
    beq     t4, t0, .Llex_esc_1
    li      t5, 'n'
    li      t0, 0x0A
    beq     t4, t5, .Llex_esc_1
    li      t5, 'r'
    li      t0, 0x0D
    beq     t4, t5, .Llex_esc_1
    li      t5, 't'
    li      t0, 0x09
    beq     t4, t5, .Llex_esc_1
    li      t5, 'b'
    li      t0, 0x08
    beq     t4, t5, .Llex_esc_1
    li      t5, 'x'
    bne     t4, t5, .Llex_err

    /* \xHH escape */
    addi    t5, s2, 2
    bgeu    t5, s3, .Llex_err               /* need 2 hex digits */
    lbu     a0, 1(s2)
    call    _lex_hex_val
    bltz    a0, .Llex_err
    slli    t6, a0, 4
    lbu     a0, 2(s2)
    call    _lex_hex_val
    bltz    a0, .Llex_err
    or      t0, t6, a0
    addi    s2, s2, 3
    addi    s5, s5, 3
    j       .Llex_str_emit

.Llex_esc_1:
    addi    s2, s2, 1
    addi    s5, s5, 1

.Llex_str_emit:
    bgeu    t3, t2, .Llex_oom
    add     t5, t1, t3
    sb      t0, 0(t5)
    addi    t3, t3, 1
    j       .Llex_str_loop

.Llex_str_done:
    addi    s2, s2, 1                       /* skip closing '"' */
    addi    s5, s5, 1
    li      t0, TOK_STR
    sw      t0, ITTY_TOK_OFF_KIND(s1)
    sw      t1, ITTY_TOK_OFF_VAL(s1)
    sw      t3, ITTY_TOK_OFF_LEN(s1)
    j       .Llex_ok

    /* --- Unsigned integer literal (dec, 0x hex, 0b bin; optional '_' sep) --- */
.Llex_int_pos:
    li      t2, 0                           /* acc */
    li      t3, 0                           /* digit_count */
    li      a2, 0                           /* prev_was_underscore */
    li      t4, 107374182                   /* 0x40000000 / 10 */
    li      t5, 4                           /* 0x40000000 % 10 */
    li      t6, 10                          /* base */

    /* Check for 0x/0X (hex) or 0b/0B (binary) prefix */
    lbu     t0, 0(s2)
    li      t1, '0'
    bne     t0, t1, .Llex_int_loop
    addi    t0, s2, 1
    bgeu    t0, s3, .Llex_int_loop
    lbu     t1, 0(t0)
    li      a0, 'x'
    beq     t1, a0, .Llex_int_hex
    li      a0, 'X'
    beq     t1, a0, .Llex_int_hex
    li      a0, 'b'
    beq     t1, a0, .Llex_int_bin
    li      a0, 'B'
    bne     t1, a0, .Llex_int_loop

.Llex_int_bin:
    li      t6, 2
    li      t4, 0x20000000                  /* 0x40000000 / 2 */
    li      t5, 0
    addi    s2, s2, 2
    addi    s5, s5, 2
    j       .Llex_int_loop

.Llex_int_hex:
    li      t6, 16
    li      t4, 0x04000000                  /* 0x40000000 / 16 */
    li      t5, 0
    addi    s2, s2, 2
    addi    s5, s5, 2

.Llex_int_loop:
    bgeu    s2, s3, .Llex_int_end
    lbu     t0, 0(s2)
    li      a0, '_'
    bne     t0, a0, .Llex_int_digit
    beqz    t3, .Llex_err                   /* leading '_' after prefix */
    bnez    a2, .Llex_err                   /* double '__' */
    li      a2, 1
    addi    s2, s2, 1
    addi    s5, s5, 1
    j       .Llex_int_loop

.Llex_int_digit:
    addi    t1, t0, -'0'
    li      a0, 10
    bltu    t1, a0, .Llex_int_chk_base
    li      a0, 16
    bne     t6, a0, .Llex_int_end
    addi    t1, t0, -'a'
    li      a0, 6
    bltu    t1, a0, .Llex_int_hex_add10
    addi    t1, t0, -'A'
    bgeu    t1, a0, .Llex_int_end
.Llex_int_hex_add10:
    addi    t1, t1, 10

.Llex_int_chk_base:
    bgeu    t1, t6, .Llex_err               /* e.g. '2'..'9' in 0b... */
    bgtu    t2, t4, .Llex_err
    bne     t2, t4, .Llex_int_acc
    bgtu    t1, t5, .Llex_err
.Llex_int_acc:
    mul     t2, t2, t6
    add     t2, t2, t1
    addi    t3, t3, 1
    li      a2, 0
    addi    s2, s2, 1
    addi    s5, s5, 1
    j       .Llex_int_loop

.Llex_int_end:
    beqz    t3, .Llex_err                   /* empty 0x or 0b */
    bnez    a2, .Llex_err                   /* trailing '_' */
    li      a0, 10
    beq     t6, a0, .Llex_int_done
    bgeu    s2, s3, .Llex_int_done
    /* Reject trailing letter on 0x/0b literals (e.g. 0x1G, 0b1a) */
    lbu     a0, 0(s2)
    addi    t0, a0, -'a'
    li      t1, 26
    bltu    t0, t1, .Llex_err
    addi    t0, a0, -'A'
    bltu    t0, t1, .Llex_err

.Llex_int_done:
    li      t0, 0x40000000                  /* exact |INT31_MIN| = 1073741824 */
    li      t1, 0
    bne     t2, t0, .Llex_int_tag
    li      t1, 1                           /* len = 1 flags unary-minus-only */
.Llex_int_tag:
    slli    t2, t2, 1                       /* tagged 31-bit fixnum (or ITTY_FIX_MIN) */
    li      t0, TOK_INT
    sw      t0, ITTY_TOK_OFF_KIND(s1)
    sw      t2, ITTY_TOK_OFF_VAL(s1)
    sw      t1, ITTY_TOK_OFF_LEN(s1)
    j       .Llex_ok

    /* --- Identifier or keyword body --- */
.Llex_id:
    mv      t1, s2                          /* start_ptr */
    addi    s2, s2, 1
    addi    s5, s5, 1
.Llex_id_loop:
    bgeu    s2, s3, .Llex_id_done
    lbu     t0, 0(s2)
    addi    t2, t0, -'0'
    li      t3, 10
    bltu    t2, t3, .Llex_id_adv
    mv      a0, t0
    call    _lex_is_letter
    beqz    a0, .Llex_id_done
.Llex_id_adv:
    addi    s2, s2, 1
    addi    s5, s5, 1
    j       .Llex_id_loop

.Llex_id_done:
    sub     t2, s2, t1                      /* len */

    /* Match 15 keywords by length (2, 3, 4, 5, 8) */
    li      t3, 2
    beq     t2, t3, .Lkw_len2
    li      t3, 3
    beq     t2, t3, .Lkw_len3
    li      t3, 4
    beq     t2, t3, .Lkw_len4
    li      t3, 5
    beq     t2, t3, .Lkw_len5
    li      t3, 6
    beq     t2, t3, .Lkw_len6
    li      t3, 8
    beq     t2, t3, .Lkw_len8
    j       .Llex_emit_id

.Lkw_len2:
    lbu     t3, 0(t1)
    lbu     t4, 1(t1)
    li      t5, 'i'
    bne     t3, t5, .Lkw_by
    li      t5, 'f'
    beq     t4, t5, .Lkw_hit_if
    li      t5, 'n'
    bne     t4, t5, .Llex_emit_id
    li      t0, TOK_KW_IN
    j       .Llex_emit_kw
.Lkw_hit_if:
    li      t0, TOK_KW_IF
    j       .Llex_emit_kw
.Lkw_by:
    li      t5, 'b'
    bne     t3, t5, .Llex_emit_id
    li      t5, 'y'
    bne     t4, t5, .Llex_emit_id
    li      t0, TOK_KW_BY
    j       .Llex_emit_kw

.Lkw_len3:
    lbu     t3, 0(t1)
    lbu     t4, 1(t1)
    lbu     t5, 2(t1)
    /* "imp" */
    li      t6, 'i'
    bne     t3, t6, .Lkw_fun
    li      t6, 'm'
    bne     t4, t6, .Llex_emit_id
    li      t6, 'p'
    bne     t5, t6, .Llex_emit_id
    li      t0, TOK_KW_IMP
    j       .Llex_emit_kw
.Lkw_fun:
    li      t6, 'f'
    bne     t3, t6, .Lkw_var
    li      t6, 'u'
    bne     t4, t6, .Lkw_for
    li      t6, 'n'
    bne     t5, t6, .Llex_emit_id
    li      t0, TOK_KW_FUN
    j       .Llex_emit_kw
.Lkw_for:
    li      t6, 'o'
    bne     t4, t6, .Llex_emit_id
    li      t6, 'r'
    bne     t5, t6, .Llex_emit_id
    li      t0, TOK_KW_FOR
    j       .Llex_emit_kw
.Lkw_var:
    li      t6, 'v'
    bne     t3, t6, .Lkw_ret
    li      t6, 'a'
    bne     t4, t6, .Llex_emit_id
    li      t6, 'r'
    bne     t5, t6, .Llex_emit_id
    li      t0, TOK_KW_VAR
    j       .Llex_emit_kw
.Lkw_ret:
    li      t6, 'r'
    bne     t3, t6, .Llex_emit_id
    li      t6, 'e'
    bne     t4, t6, .Llex_emit_id
    li      t6, 't'
    bne     t5, t6, .Llex_emit_id
    li      t0, TOK_KW_RET
    j       .Llex_emit_kw

.Lkw_len4:
    lbu     t3, 0(t1)
    li      t4, 'e'
    bne     t3, t4, .Lkw_true
    lbu     t3, 1(t1)
    li      t4, 'l'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 2(t1)
    li      t4, 's'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 3(t1)
    li      t4, 'e'
    bne     t3, t4, .Llex_emit_id
    li      t0, TOK_KW_ELSE
    j       .Llex_emit_kw
.Lkw_true:
    li      t4, 't'
    bne     t3, t4, .Lkw_null
    lbu     t3, 1(t1)
    li      t4, 'r'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 2(t1)
    li      t4, 'u'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 3(t1)
    li      t4, 'e'
    bne     t3, t4, .Llex_emit_id
    li      t0, TOK_KW_TRUE
    j       .Llex_emit_kw
.Lkw_null:
    li      t4, 'n'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 1(t1)
    li      t4, 'u'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 2(t1)
    li      t4, 'l'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 3(t1)
    li      t4, 'l'
    bne     t3, t4, .Llex_emit_id
    li      t0, TOK_KW_NULL
    j       .Llex_emit_kw

.Lkw_len5:
    lbu     t3, 0(t1)
    li      t4, 'w'
    bne     t3, t4, .Lkw_false
    lbu     t3, 1(t1)
    li      t4, 'h'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 2(t1)
    li      t4, 'i'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 3(t1)
    li      t4, 'l'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 4(t1)
    li      t4, 'e'
    bne     t3, t4, .Llex_emit_id
    li      t0, TOK_KW_WHILE
    j       .Llex_emit_kw
.Lkw_false:
    li      t4, 'f'
    bne     t3, t4, .Lkw_break
    lbu     t3, 1(t1)
    li      t4, 'a'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 2(t1)
    li      t4, 'l'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 3(t1)
    li      t4, 's'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 4(t1)
    li      t4, 'e'
    bne     t3, t4, .Llex_emit_id
    li      t0, TOK_KW_FALSE
    j       .Llex_emit_kw
.Lkw_break:
    li      t4, 'b'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 1(t1)
    li      t4, 'r'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 2(t1)
    li      t4, 'e'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 3(t1)
    li      t4, 'a'
    bne     t3, t4, .Llex_emit_id
    lbu     t3, 4(t1)
    li      t4, 'k'
    bne     t3, t4, .Llex_emit_id
    li      t0, TOK_KW_BREAK
    j       .Llex_emit_kw

.Lkw_len6:
    lbu     t3, 0(t1); li t4, 'a'; bne t3, t4, .Llex_emit_id
    lbu     t3, 1(t1); li t4, 's'; bne t3, t4, .Llex_emit_id
    lbu     t3, 2(t1); li t4, 's'; bne t3, t4, .Llex_emit_id
    lbu     t3, 3(t1); li t4, 'e'; bne t3, t4, .Llex_emit_id
    lbu     t3, 4(t1); li t4, 'r'; bne t3, t4, .Llex_emit_id
    lbu     t3, 5(t1); li t4, 't'; bne t3, t4, .Llex_emit_id
    li      t0, TOK_KW_ASSERT
    j       .Llex_emit_kw

.Lkw_len8:
    lbu     t3, 0(t1); li t4, 'c'; bne t3, t4, .Llex_emit_id
    lbu     t3, 1(t1); li t4, 'o'; bne t3, t4, .Llex_emit_id
    lbu     t3, 2(t1); li t4, 'n'; bne t3, t4, .Llex_emit_id
    lbu     t3, 3(t1); li t4, 't'; bne t3, t4, .Llex_emit_id
    lbu     t3, 4(t1); li t4, 'i'; bne t3, t4, .Llex_emit_id
    lbu     t3, 5(t1); li t4, 'n'; bne t3, t4, .Llex_emit_id
    lbu     t3, 6(t1); li t4, 'u'; bne t3, t4, .Llex_emit_id
    lbu     t3, 7(t1); li t4, 'e'; bne t3, t4, .Llex_emit_id
    li      t0, TOK_KW_CONTINUE
    j       .Llex_emit_kw

.Llex_emit_kw:
    sw      t0, ITTY_TOK_OFF_KIND(s1)
    j       .Llex_ok

.Llex_emit_id:
    li      t0, TOK_ID
    sw      t0, ITTY_TOK_OFF_KIND(s1)
    sw      t1, ITTY_TOK_OFF_VAL(s1)
    sw      t2, ITTY_TOK_OFF_LEN(s1)

.Llex_ok:
    li      a0, ITTY_ERR_OK
    j       .Llex_ret

.Llex_oom:
    li      a0, ITTY_ERR_RESOURCE
    j       .Llex_ret

.Llex_err:
    li      a0, ITTY_ERR_LEX

.Llex_ret:
    sw      s2, ITTY_LEX_OFF_CUR_PTR(s0)
    sw      s4, ITTY_LEX_OFF_LINE(s0)
    sw      s5, ITTY_LEX_OFF_COL(s0)

    lw      s5,  4(sp)
    lw      s4,  8(sp)
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size itty_lex_next, . - itty_lex_next
