/*
 * ============================================================================
 * Itty Compiler — Recursive-Descent Parser & Bytecode Emitter (`itty_parse.S`)
 * ============================================================================
 * Implements the full `itty` grammar with 1-token lookahead over `itty_lex_next`,
 * bounded recursion depth (`COMP_MAX_PARSE_DEPTH`), hoisted `var` scope trees,
 * and 1..3 B byte-stream bytecode emission with 3-byte fixup placeholders.
 *
 * Reference: README.md §Grammar, oasis32/README.md §5.3–§5.4
 * ============================================================================
 */

#include "itty_comp.h"

.section .text.itty_parse, "ax", @progbits

/* ----------------------------------------------------------------------------
 * Token Lookahead Helpers
 * ---------------------------------------------------------------------------- */

/* _p_advance(a0 = comp) -> a0 = ITTY_ERR_OK | ERR_LEX | ERR_RESOURCE */
.type   _p_advance, @function
_p_advance:
    lw      t0, COMP_OFF_HAS_PEEK(a0)
    beqz    t0, .Lpa_lex
    sw      zero, COMP_OFF_HAS_PEEK(a0)
    /* Copy 24-byte peek_tok -> cur_tok */
    addi    t1, a0, COMP_OFF_PEEK_TOK
    addi    t2, a0, COMP_OFF_CUR_TOK
    lw      t3,  0(t1); sw t3,  0(t2)
    lw      t3,  4(t1); sw t3,  4(t2)
    lw      t3,  8(t1); sw t3,  8(t2)
    lw      t3, 12(t1); sw t3, 12(t2)
    lw      t3, 16(t1); sw t3, 16(t2)
    lw      t3, 20(t1); sw t3, 20(t2)
    li      a0, ITTY_ERR_OK
    ret
.Lpa_lex:
    addi    a1, a0, COMP_OFF_CUR_TOK
    addi    a0, a0, COMP_OFF_LEX_CTX
    tail    itty_lex_next
.size _p_advance, . - _p_advance

/* _p_peek_kind(a0 = comp) -> (a0 = kind, a1 = err) */
.type   _p_peek_kind, @function
_p_peek_kind:
    lw      t0, COMP_OFF_HAS_PEEK(a0)
    bnez    t0, .Lpp_have
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    mv      s0, a0
    addi    a1, s0, COMP_OFF_PEEK_TOK
    addi    a0, s0, COMP_OFF_LEX_CTX
    call    itty_lex_next
    bnez    a0, .Lpp_err
    li      t0, 1
    sw      t0, COMP_OFF_HAS_PEEK(s0)
    mv      a0, s0
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
.Lpp_have:
    lw      a0, (COMP_OFF_PEEK_TOK + ITTY_TOK_OFF_KIND)(a0)
    li      a1, ITTY_ERR_OK
    ret
.Lpp_err:
    mv      a1, a0
    li      a0, 0
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _p_peek_kind, . - _p_peek_kind

/* _p_expect(a0 = comp, a1 = exp_kind) -> a0 = err */
.type   _p_expect, @function
_p_expect:
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(a0)
    bne     t0, a1, .Lpe_syn
    tail    _p_advance
.Lpe_syn:
    li      a0, ITTY_ERR_SYNTAX
    ret
.size _p_expect, . - _p_expect


/* ----------------------------------------------------------------------------
 * Bytecode Emission & Jump Patching Helpers
 * ---------------------------------------------------------------------------- */

/* _record_line(a0 = comp, t6 = link) -> t0 = err (preserves a0, a1, a2, s*)
 *   Emits 2-byte delta (dip, dline) or 5-byte escape (0xFF, ip16, line16)
 *   into comp->line_buf whenever comp->emit_line changes.
 */
.type   _record_line, @function
_record_line:
    lw      t0, COMP_OFF_EMIT_LINE(a0)
    beqz    t0, .Lrl_ok
    lw      t1, COMP_OFF_LAST_LINE_NUM(a0)
    beq     t0, t1, .Lrl_ok
    lw      t2, COMP_OFF_CODE_LEN(a0)       /* cur_ip */
    lw      t3, COMP_OFF_LINE_LEN(a0)
    lw      t4, COMP_OFF_LINE_CAP(a0)
    sub     t4, t4, t3                      /* avail */

    beqz    t1, .Lrl_esc
    lw      t5, COMP_OFF_LAST_LINE_IP(a0)
    sub     t5, t2, t5                      /* dip */
    li      a3, 255
    bgeu    t5, a3, .Lrl_esc
    sub     a3, t0, t1                      /* dline */
    blez    a3, .Lrl_esc
    li      t1, 255
    bgeu    a3, t1, .Lrl_esc

    /* Normal 2-byte delta record */
    li      t1, 2
    bltu    t4, t1, .Lrl_oom
    lw      t4, COMP_OFF_LINE_BUF(a0)
    add     t4, t4, t3
    sb      t5, 0(t4)
    sb      a3, 1(t4)
    addi    t3, t3, 2
    j       .Lrl_upd

.Lrl_esc:
    /* 5-byte absolute reset/escape record */
    li      t1, 5
    bltu    t4, t1, .Lrl_oom
    lw      t4, COMP_OFF_LINE_BUF(a0)
    add     t4, t4, t3
    li      t5, 0xFF
    sb      t5, 0(t4)
    sb      t2, 1(t4)
    srli    t5, t2, 8
    sb      t5, 2(t4)
    sb      t0, 3(t4)
    srli    t5, t0, 8
    sb      t5, 4(t4)
    addi    t3, t3, 5

.Lrl_upd:
    sw      t3, COMP_OFF_LINE_LEN(a0)
    sw      t2, COMP_OFF_LAST_LINE_IP(a0)
    sw      t0, COMP_OFF_LAST_LINE_NUM(a0)
.Lrl_ok:
    li      t0, ITTY_ERR_OK
    jr      t6
.Lrl_oom:
    li      t0, ITTY_ERR_RESOURCE
    jr      t6
.size _record_line, . - _record_line

/* _emit_u8(a0 = comp, a1 = byte) -> a0 = err */
.type   _emit_u8, @function
_emit_u8:
    jal     t6, _record_line
    bnez    t0, .Leu8_oom
    lw      t0, COMP_OFF_CODE_LEN(a0)
    lw      t1, COMP_OFF_CODE_CAP(a0)
    bgeu    t0, t1, .Leu8_oom
    lw      t2, COMP_OFF_CODE_BUF(a0)
    add     t2, t2, t0
    sb      a1, 0(t2)
    addi    t0, t0, 1
    sw      t0, COMP_OFF_CODE_LEN(a0)
    sw      zero, COMP_OFF_LAST_EXPR_KIND(a0)
    li      a0, ITTY_ERR_OK
    ret
.Leu8_oom:
    li      a0, ITTY_ERR_RESOURCE
    ret
.size _emit_u8, . - _emit_u8

/* _emit_u16(a0 = comp, a1 = val16) -> a0 = err */
.type   _emit_u16, @function
_emit_u16:
    lw      t0, COMP_OFF_CODE_LEN(a0)
    lw      t1, COMP_OFF_CODE_CAP(a0)
    sub     t2, t1, t0
    li      t3, 2
    bltu    t2, t3, .Leu16_oom
    lw      t2, COMP_OFF_CODE_BUF(a0)
    add     t2, t2, t0
    sb      a1, 0(t2)
    srli    t3, a1, 8
    sb      t3, 1(t2)
    addi    t0, t0, 2
    sw      t0, COMP_OFF_CODE_LEN(a0)
    li      a0, ITTY_ERR_OK
    ret
.Leu16_oom:
    li      a0, ITTY_ERR_RESOURCE
    ret
.size _emit_u16, . - _emit_u16

/* _emit_jmp(a0 = comp, a1 = op) -> (a0 = jmp_off, a1 = err) */
.type   _emit_jmp, @function
_emit_jmp:
    jal     t6, _record_line
    bnez    t0, .Lej_oom
    lw      t0, COMP_OFF_CODE_LEN(a0)
    lw      t1, COMP_OFF_CODE_CAP(a0)
    sub     t2, t1, t0
    li      t3, 3
    bltu    t2, t3, .Lej_oom
    lw      t2, COMP_OFF_CODE_BUF(a0)
    add     t2, t2, t0
    sb      a1, 0(t2)
    sb      zero, 1(t2)
    sb      zero, 2(t2)
    addi    t3, t0, 3
    sw      t3, COMP_OFF_CODE_LEN(a0)
    sw      zero, COMP_OFF_LAST_EXPR_KIND(a0)
    mv      a0, t0
    li      a1, ITTY_ERR_OK
    ret
.Lej_oom:
    li      a0, 0
    li      a1, ITTY_ERR_RESOURCE
    ret
.size _emit_jmp, . - _emit_jmp

/* _patch_jmp(a0 = comp, a1 = jmp_off) -> a0 = err */
.type   _patch_jmp, @function
_patch_jmp:
    lw      t0, COMP_OFF_CODE_LEN(a0)
    addi    t1, a1, 3
    sub     t2, t0, t1              /* rel = cur_len - (jmp_off + 3) */
    li      t3, 32767
    bgt     t2, t3, .Lpj_oom
    li      t3, -32768
    blt     t2, t3, .Lpj_oom
    lw      t4, COMP_OFF_CODE_BUF(a0)
    add     t4, t4, a1
    sb      t2, 1(t4)
    srli    t2, t2, 8
    sb      t2, 2(t4)
    li      a0, ITTY_ERR_OK
    ret
.Lpj_oom:
    li      a0, ITTY_ERR_RESOURCE
    ret
.size _patch_jmp, . - _patch_jmp

/* _patch_loop_jmps(a0 = comp, a1 = base_idx, a2 = cont_target, a3 = break_target, a4 = outer_scope)
 *   -> a0 = err
 *   Patches all break/continue jumps recorded since base_idx (both OP_POP_ENVS
 *   count and OP_JMP s16 relative offset) and resets COMP_OFF_NUM_LOOP_JMPS.
 */
.type   _patch_loop_jmps, @function
_patch_loop_jmps:
    lw      t0, COMP_OFF_NUM_LOOP_JMPS(a0)
    lw      t1, COMP_OFF_LOOP_JMPS(a0)
    lw      t2, COMP_OFF_SCOPES(a0)
    lw      t3, COMP_OFF_CODE_BUF(a0)
    mv      t4, a1                  /* i = base_idx */
.Lplj_loop:
    bgeu    t4, t0, .Lplj_done
    slli    t5, t4, 3               /* * CLJMP_SIZE (8) */
    add     t5, t1, t5              /* &loop_jmps[i] */
    lw      a5, CLJMP_OFF_JMP_OFF(t5)
    lhu     a6, CLJMP_OFF_FROM_SCOPE(t5)
    lhu     a7, CLJMP_OFF_IS_BREAK(t5)

    /* Count enclosing block scopes with has_env (bit 1) in [from_scope .. outer_scope) */
    li      t6, 0                   /* n_envs */
.Lplj_walk:
    beq     a6, a4, .Lplj_walk_done
    li      t5, CSCOPE_SIZE
    mul     t5, a6, t5
    add     t5, t2, t5              /* &scopes[a6] */
    lhu     a6, CSCOPE_OFF_PARENT(t5)
    lhu     t5, CSCOPE_OFF_IS_FUN(t5)
    andi    t5, t5, 2
    beqz    t5, .Lplj_walk
    addi    t6, t6, 1
    j       .Lplj_walk
.Lplj_walk_done:
    /* Patch OP_POP_ENVS u8 operand at jmp_off - 1 */
    add     t5, t3, a5
    sb      t6, -1(t5)

    /* Compute relative jump: rel = target - (jmp_off + 3) */
    mv      t6, a2                  /* cont_target */
    beqz    a7, .Lplj_rel
    mv      t6, a3                  /* break_target */
.Lplj_rel:
    addi    a5, a5, 3
    sub     t6, t6, a5
    li      a6, 32767
    bgt     t6, a6, .Lplj_oom
    li      a6, -32768
    blt     t6, a6, .Lplj_oom
    sb      t6, 1(t5)
    srli    t6, t6, 8
    sb      t6, 2(t5)

    addi    t4, t4, 1
    j       .Lplj_loop
.Lplj_done:
    sw      a1, COMP_OFF_NUM_LOOP_JMPS(a0)
    li      a0, ITTY_ERR_OK
    ret
.Lplj_oom:
    sw      a1, COMP_OFF_NUM_LOOP_JMPS(a0)
    li      a0, ITTY_ERR_RESOURCE
    ret
.size _patch_loop_jmps, . - _patch_loop_jmps


/* ----------------------------------------------------------------------------
 * Scope, Var & Fixup Helpers
 * ---------------------------------------------------------------------------- */

/* _scope_push(a0 = comp, a1 = is_fun) -> (a0 = scope_id, a1 = err) */
.type   _scope_push, @function
_scope_push:
    lw      t0, COMP_OFF_NUM_SCOPES(a0)
    li      t1, COMP_MAX_SCOPES
    bgeu    t0, t1, .Lspu_oom

    lw      t2, COMP_OFF_SCOPES(a0)
    li      t3, CSCOPE_SIZE
    mul     t3, t0, t3
    add     t2, t2, t3              /* &scopes[t0] */

    lw      t4, COMP_OFF_CUR_SCOPE(a0)
    sh      t4, CSCOPE_OFF_PARENT(t2)
    lw      t4, COMP_OFF_CUR_MOD(a0)
    sh      t4, CSCOPE_OFF_MOD_IDX(t2)
    li      t4, COMP_NONE
    sh      t4, CSCOPE_OFF_VAR_HEAD(t2)
    sh      zero, CSCOPE_OFF_VAR_COUNT(t2)
    sh      a1, CSCOPE_OFF_IS_FUN(t2)

    addi    t1, t0, 1
    sw      t1, COMP_OFF_NUM_SCOPES(a0)
    sw      t0, COMP_OFF_CUR_SCOPE(a0)
    mv      a0, t0
    li      a1, ITTY_ERR_OK
    ret
.Lspu_oom:
    li      a0, 0
    li      a1, ITTY_ERR_RESOURCE
    ret
.size _scope_push, . - _scope_push

/* _scope_add_var(a0 = comp, a1 = sym_id) -> (a0 = slot_idx, a1 = err) */
.type   _scope_add_var, @function
_scope_add_var:
    lw      t0, COMP_OFF_CUR_SCOPE(a0)
    lw      t1, COMP_OFF_SCOPES(a0)
    li      t2, CSCOPE_SIZE
    mul     t2, t0, t2
    add     t1, t1, t2              /* t1 = &cur_scope */

    /* Check duplicate in cur_scope */
    lhu     t2, CSCOPE_OFF_VAR_HEAD(t1)
    lw      t3, COMP_OFF_VARS(a0)
.Lsav_dup:
    li      t4, COMP_NONE
    beq     t2, t4, .Lsav_add
    slli    t4, t2, 3               /* * CVAR_SIZE (8) */
    add     t4, t3, t4
    lhu     t5, CVAR_OFF_SYM_ID(t4)
    beq     t5, a1, .Lsav_is_dup
    lhu     t2, CVAR_OFF_NEXT(t4)
    j       .Lsav_dup

.Lsav_is_dup:
    lw      t5, COMP_OFF_DEFERRED_ERR(a0)
    bnez    t5, .Lsav_dup_ret
    li      t5, ITTY_ERR_NAME
    sw      t5, COMP_OFF_DEFERRED_ERR(a0)
    lw      t5, COMP_OFF_CUR_MOD(a0)
    sh      t5, COMP_OFF_DEFERRED_MOD(a0)
    lw      t5, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LINE)(a0)
    sh      t5, COMP_OFF_DEFERRED_LINE(a0)
.Lsav_dup_ret:
    li      a0, 0
    li      a1, ITTY_ERR_OK
    ret

.Lsav_add:
    lhu     t2, CSCOPE_OFF_VAR_COUNT(t1)
    li      t4, 256
    bgeu    t2, t4, .Lsav_oom

    lw      t4, COMP_OFF_NUM_VARS(a0)
    li      t5, COMP_MAX_VARS
    bgeu    t4, t5, .Lsav_oom

    slli    t5, t4, 3
    add     t5, t3, t5              /* &vars[t4] */
    lhu     t6, CSCOPE_OFF_VAR_HEAD(t1)
    sh      t6, CVAR_OFF_NEXT(t5)
    sh      a1, CVAR_OFF_SYM_ID(t5)
    sh      t2, CVAR_OFF_SLOT_IDX(t5)
    lw      t6, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LINE)(a0)
    sh      t6, CVAR_OFF_LINE(t5)

    sh      t4, CSCOPE_OFF_VAR_HEAD(t1)
    addi    t6, t2, 1
    sh      t6, CSCOPE_OFF_VAR_COUNT(t1)
    addi    t4, t4, 1
    sw      t4, COMP_OFF_NUM_VARS(a0)

    mv      a0, t2
    li      a1, ITTY_ERR_OK
    ret
.Lsav_oom:
    li      a0, 0
    li      a1, ITTY_ERR_RESOURCE
    ret
.size _scope_add_var, . - _scope_add_var

/* _emit_unres(a0 = comp, a1 = sym_id, a2 = is_assign) -> a0 = err */
.type   _emit_unres, @function
_emit_unres:
    jal     t6, _record_line
    bnez    t0, .Leu_oom
    lw      t0, COMP_OFF_NUM_FIXUPS(a0)
    li      t1, COMP_MAX_FIXUPS
    bgeu    t0, t1, .Leu_oom

    lw      t2, COMP_OFF_CODE_LEN(a0)
    lw      t3, COMP_OFF_CODE_CAP(a0)
    sub     t4, t3, t2
    li      t5, 3
    bltu    t4, t5, .Leu_oom

    /* Emit 3-byte placeholder */
    lw      t4, COMP_OFF_CODE_BUF(a0)
    add     t4, t4, t2
    li      t5, OP_UNRES_GET
    beqz    a2, .Leu_op
    li      t5, OP_UNRES_SET
.Leu_op:
    sb      t5, 0(t4)
    sb      zero, 1(t4)
    sb      zero, 2(t4)
    addi    t5, t2, 3
    sw      t5, COMP_OFF_CODE_LEN(a0)
    sw      zero, COMP_OFF_LAST_EXPR_KIND(a0)

    /* Record CompFixup */
    lw      t4, COMP_OFF_FIXUPS(a0)
    li      t5, CFIX_SIZE
    mul     t5, t0, t5
    add     t4, t4, t5
    sw      t2, CFIX_OFF_BC_OFF(t4)
    lw      t5, COMP_OFF_CUR_SCOPE(a0)
    sh      t5, CFIX_OFF_SCOPE_ID(t4)
    sh      a1, CFIX_OFF_SYM_ID(t4)
    sb      a2, CFIX_OFF_IS_ASSIGN(t4)
    sh      zero, CFIX_OFF_FIELD_SYM(t4)
    lw      t5, COMP_OFF_EMIT_LINE(a0)
    sh      t5, CFIX_OFF_LINE(t4)

    addi    t0, t0, 1
    sw      t0, COMP_OFF_NUM_FIXUPS(a0)
    li      a0, ITTY_ERR_OK
    ret
.Leu_oom:
    li      a0, ITTY_ERR_RESOURCE
    ret
.size _emit_unres, . - _emit_unres


/* ----------------------------------------------------------------------------
 * Recursive-Descent Grammar
 * ---------------------------------------------------------------------------- */

/* _parse_block(a0 = comp, a1 = is_fun) -> a0 = err */
.type   _parse_block, @function
_parse_block:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)

    mv      s0, a0                  /* comp */
    mv      s1, a1                  /* is_fun */

    li      a1, TOK_LCURLY
    call    _p_expect
    bnez    a0, .Lpb_ret

    mv      a0, s0
    mv      a1, s1
    call    _scope_push
    bnez    a1, .Lpb_err_a1
    mv      s2, a0                  /* new scope_id */

    /* Emit 2-byte placeholder OP_PUSH_ENV 0 */
    lw      s3, COMP_OFF_CODE_LEN(s0)
    mv      a0, s0
    li      a1, OP_PUSH_ENV
    call    _emit_u8
    bnez    a0, .Lpb_ret
    mv      a0, s0
    li      a1, 0
    call    _emit_u8
    bnez    a0, .Lpb_ret

    /* Parse statements until '}' */
    mv      a0, s0
    li      a1, TOK_RCURLY
    call    _parse_stmts
    bnez    a0, .Lpb_ret

    mv      a0, s0
    li      a1, TOK_RCURLY
    call    _p_expect
    bnez    a0, .Lpb_ret

    /* Patch OP_PUSH_ENV or elide if var_count == 0 */
    lw      t0, COMP_OFF_SCOPES(s0)
    li      t1, CSCOPE_SIZE
    mul     t1, s2, t1
    add     t0, t0, t1              /* &scopes[s2] */
    lhu     t2, CSCOPE_OFF_VAR_COUNT(t0)
    lhu     t3, CSCOPE_OFF_PARENT(t0)
    sw      t3, COMP_OFF_CUR_SCOPE(s0)

    lw      t4, COMP_OFF_CODE_BUF(s0)
    add     t4, t4, s3
    bnez    t2, .Lpb_has_vars
    sb      zero, 0(t4)             /* OP_NOP */
    sb      zero, 1(t4)             /* OP_NOP */
    li      a0, ITTY_ERR_OK
    j       .Lpb_ret

.Lpb_has_vars:
    /* Mark this block scope as having a runtime Env frame (bit 1 = 0x02) */
    lhu     t5, CSCOPE_OFF_IS_FUN(t0)
    ori     t5, t5, 2
    sh      t5, CSCOPE_OFF_IS_FUN(t0)
    sb      t2, 1(t4)               /* patch slot count */
    mv      a0, s0
    li      a1, OP_POP_ENV
    call    _emit_u8
    j       .Lpb_ret

.Lpb_err_a1:
    mv      a0, a1
.Lpb_ret:
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _parse_block, . - _parse_block


/* _parse_stmts(a0 = comp, a1 = stop_kind) -> a0 = err */
.type   _parse_stmts, @function
_parse_stmts:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    mv      s0, a0
    mv      s1, a1

.Lps_loop:
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    beq     t0, s1, .Lps_ok
    li      t1, TOK_EOF
    beq     t0, t1, .Lps_syn        /* unexpected EOF before '}' */
    mv      a0, s0
    call    _parse_stmt
    bnez    a0, .Lps_ret
    j       .Lps_loop

.Lps_ok:
    li      a0, ITTY_ERR_OK
    j       .Lps_ret
.Lps_syn:
    li      a0, ITTY_ERR_SYNTAX
.Lps_ret:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _parse_stmts, . - _parse_stmts


/* _parse_stmt(a0 = comp) -> a0 = err */
.type   _parse_stmt, @function
_parse_stmt:
    addi    sp, sp, -48
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)
    sw      s3, 28(sp)

    mv      s0, a0

    /* Recursion depth check */
    lw      t0, COMP_OFF_PARSE_DEPTH(s0)
    addi    t0, t0, 1
    li      t1, COMP_MAX_PARSE_DEPTH
    bgtu    t0, t1, .Lpst_oom_no_dec
    sw      t0, COMP_OFF_PARSE_DEPTH(s0)

    /* Track active source line for bytecode emission */
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LINE)(s0)
    sw      t0, COMP_OFF_EMIT_LINE(s0)

    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_KW_VAR
    beq     t0, t1, .Lpst_var
    li      t1, TOK_KW_RET
    beq     t0, t1, .Lpst_ret_stmt
    li      t1, TOK_KW_IF
    beq     t0, t1, .Lpst_if
    li      t1, TOK_KW_WHILE
    beq     t0, t1, .Lpst_while
    li      t1, TOK_KW_FOR
    beq     t0, t1, .Lpst_for
    li      t1, TOK_KW_BREAK
    beq     t0, t1, .Lpst_break
    li      t1, TOK_KW_CONTINUE
    beq     t0, t1, .Lpst_continue
    li      t1, TOK_KW_ASSERT
    beq     t0, t1, .Lpst_assert
    li      t1, TOK_ID
    bne     t0, t1, .Lpst_expr

    /* LL(2) check: id '=' expr ';' vs expr ';' */
    mv      a0, s0
    call    _p_peek_kind
    bnez    a1, .Lpst_err_a1
    li      t1, TOK_EQUAL
    beq     a0, t1, .Lpst_assign
    j       .Lpst_expr

/* --- varstmt: 'var' id '=' expr ';' --- */
.Lpst_var:
    mv      a0, s0
    call    _p_advance
    bnez    a0, .Lpst_done
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_ID
    bne     t0, t1, .Lpst_syn

    mv      a0, s0
    lw      a1, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_VAL)(s0)
    lw      a2, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LEN)(s0)
    call    comp_intern_sym
    bnez    a1, .Lpst_err_a1
    mv      s1, a0                  /* sym_id */

    mv      a0, s0
    mv      a1, s1
    call    _scope_add_var
    bnez    a1, .Lpst_err_a1
    mv      s2, a0                  /* slot_idx */

    mv      a0, s0
    call    _p_advance              /* consume id */
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, TOK_EQUAL
    call    _p_expect
    bnez    a0, .Lpst_done
    mv      a0, s0
    call    _parse_expr
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, TOK_SEMI
    call    _p_expect
    bnez    a0, .Lpst_done

    mv      a0, s0
    li      a1, OP_INIT_LOCAL
    call    _emit_u8
    bnez    a0, .Lpst_done
    mv      a0, s0
    mv      a1, s2
    call    _emit_u8
    j       .Lpst_done

/* --- assignstmt: id '=' expr ';' --- */
.Lpst_assign:
    mv      a0, s0
    lw      a1, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_VAL)(s0)
    lw      a2, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LEN)(s0)
    call    comp_intern_sym
    bnez    a1, .Lpst_err_a1
    mv      s1, a0                  /* sym_id */

    mv      a0, s0
    call    _p_advance              /* consume id */
    bnez    a0, .Lpst_done
    mv      a0, s0
    call    _p_advance              /* consume '=' */
    bnez    a0, .Lpst_done
    mv      a0, s0
    call    _parse_expr
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, TOK_SEMI
    call    _p_expect
    bnez    a0, .Lpst_done

    mv      a0, s0
    mv      a1, s1
    li      a2, 1                   /* is_assign = 1 */
    call    _emit_unres
    j       .Lpst_done

/* --- retstmt: 'ret' expr ';' --- */
.Lpst_ret_stmt:
    /* Check in_fun (bit 0) on cur_scope; record deferred ERR_CALL if not */
    lw      t0, COMP_OFF_CUR_SCOPE(s0)
    lw      t1, COMP_OFF_SCOPES(s0)
    li      t2, CSCOPE_SIZE
    mul     t2, t0, t2
    add     t1, t1, t2
    lhu     t2, CSCOPE_OFF_IS_FUN(t1)
    andi    t2, t2, 1
    bnez    t2, .Lpst_ret_parse
    lw      t3, COMP_OFF_DEFERRED_ERR(s0)
    bnez    t3, .Lpst_ret_parse
    li      t3, ITTY_ERR_CALL
    sw      t3, COMP_OFF_DEFERRED_ERR(s0)
    lw      t3, COMP_OFF_CUR_MOD(s0)
    sh      t3, COMP_OFF_DEFERRED_MOD(s0)
    lw      t3, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LINE)(s0)
    sh      t3, COMP_OFF_DEFERRED_LINE(s0)

.Lpst_ret_parse:
    mv      a0, s0
    call    _p_advance              /* consume 'ret' */
    bnez    a0, .Lpst_done
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_SEMI
    beq     t0, t1, .Lpst_ret_bare
    mv      a0, s0
    call    _parse_expr
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, TOK_SEMI
    call    _p_expect
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, OP_RET
    call    _emit_u8
    j       .Lpst_done
.Lpst_ret_bare:
    mv      a0, s0
    call    _p_advance              /* consume ';' */
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, OP_RET_NULL
    call    _emit_u8
    j       .Lpst_done

/* --- assertstmt: 'assert' '(' expr { ',' expr } ')' ';' --- */
.Lpst_assert:
    lw      s1, COMP_OFF_EMIT_LINE(s0)  /* remember assert line */
    mv      a0, s0
    call    _p_advance                  /* consume 'assert' */
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, TOK_LPAREN
    call    _p_expect
    bnez    a0, .Lpst_done
    mv      a0, s0
    call    _parse_expr                 /* eval cond */
    bnez    a0, .Lpst_done

    /* Skip message evaluation + fail call if cond is true */
    sw      s1, COMP_OFF_EMIT_LINE(s0)
    mv      a0, s0
    li      a1, OP_JMP_IF_TRUE
    call    _emit_jmp
    bnez    a1, .Lpst_err_a1
    mv      s2, a0                      /* s2 = pass_jmp_off */

    /* Push std.fail builtin directly (works without `imp "std";`) */
    mv      a0, s0
    li      a1, OP_CONST_BUILTIN
    call    _emit_u8
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, ITTY_BI_FAIL
    call    _emit_u8
    bnez    a0, .Lpst_done

    li      s3, 0                       /* s3 = msg argc */
.Lpst_asrt_args:
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_COMMA
    bne     t0, t1, .Lpst_asrt_end
    mv      a0, s0
    call    _p_advance                  /* consume ',' */
    bnez    a0, .Lpst_done
    li      t0, 255
    bgeu    s3, t0, .Lpst_oom
    mv      a0, s0
    call    _parse_expr
    bnez    a0, .Lpst_done
    addi    s3, s3, 1
    j       .Lpst_asrt_args

.Lpst_asrt_end:
    mv      a0, s0
    li      a1, TOK_RPAREN
    call    _p_expect
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, TOK_SEMI
    call    _p_expect
    bnez    a0, .Lpst_done

    /* Emit OP_CALL argc tagged with the assert line, then patch pass jump */
    sw      s1, COMP_OFF_EMIT_LINE(s0)
    mv      a0, s0
    li      a1, OP_CALL
    call    _emit_u8
    bnez    a0, .Lpst_done
    mv      a0, s0
    mv      a1, s3
    call    _emit_u8
    bnez    a0, .Lpst_done

    mv      a0, s0
    mv      a1, s2
    call    _patch_jmp
    j       .Lpst_done

/* --- ifstmt: 'if' '(' expr ')' '{' stmts '}' ['else' '{' stmts '}'] --- */
.Lpst_if:
    mv      a0, s0
    call    _p_advance              /* consume 'if' */
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, TOK_LPAREN
    call    _p_expect
    bnez    a0, .Lpst_done
    mv      a0, s0
    call    _parse_expr
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, TOK_RPAREN
    call    _p_expect
    bnez    a0, .Lpst_done

    mv      a0, s0
    li      a1, OP_JMP_IF_FALSE
    call    _emit_jmp
    bnez    a1, .Lpst_err_a1
    mv      s1, a0                  /* j_false */

    /* Inherit cur_scope.in_fun (bit 0 only; has_env set at block close) */
    lw      t0, COMP_OFF_CUR_SCOPE(s0)
    lw      t1, COMP_OFF_SCOPES(s0)
    li      t2, CSCOPE_SIZE
    mul     t2, t0, t2
    add     t1, t1, t2
    lhu     s2, CSCOPE_OFF_IS_FUN(t1)
    andi    s2, s2, 1

    mv      a0, s0
    mv      a1, s2
    call    _parse_block
    bnez    a0, .Lpst_done

    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_KW_ELSE
    beq     t0, t1, .Lpst_else

    mv      a0, s0
    mv      a1, s1
    call    _patch_jmp
    j       .Lpst_done

.Lpst_else:
    mv      a0, s0
    li      a1, OP_JMP
    call    _emit_jmp
    bnez    a1, .Lpst_err_a1
    mv      s3, a0                  /* j_end */

    mv      a0, s0
    mv      a1, s1
    call    _patch_jmp
    bnez    a0, .Lpst_done

    mv      a0, s0
    call    _p_advance              /* consume 'else' */
    bnez    a0, .Lpst_done
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_KW_IF
    beq     t0, t1, .Lpst_else_if
    mv      a0, s0
    mv      a1, s2
    call    _parse_block
    bnez    a0, .Lpst_done
    j       .Lpst_else_end
.Lpst_else_if:
    mv      a0, s0
    call    _parse_stmt
    bnez    a0, .Lpst_done
.Lpst_else_end:
    mv      a0, s0
    mv      a1, s3
    call    _patch_jmp
    j       .Lpst_done

/* --- whilestmt: 'while' '(' expr ')' '{' stmts '}' --- */
.Lpst_while:
    mv      a0, s0
    call    _p_advance              /* consume 'while' */
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, TOK_LPAREN
    call    _p_expect
    bnez    a0, .Lpst_done

    /* Reserve 2-byte slot A before loop_top for hoisted OP_ALLOC_ENV */
    lw      t0, COMP_OFF_CODE_LEN(s0)
    sw      t0, 12(sp)              /* slot_a_off */
    mv      a0, s0; li a1, OP_NOP; call _emit_u8; bnez a0, .Lpst_done
    mv      a0, s0; li a1, OP_NOP; call _emit_u8; bnez a0, .Lpst_done

    lw      s1, COMP_OFF_CODE_LEN(s0)   /* loop_top */
    mv      a0, s0
    call    _parse_expr
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, TOK_RPAREN
    call    _p_expect
    bnez    a0, .Lpst_done

    mv      a0, s0
    li      a1, OP_JMP_IF_FALSE
    call    _emit_jmp
    bnez    a1, .Lpst_err_a1
    mv      s2, a0                  /* j_end */

    /* Save loop state on stack:
       0(sp)=old_depth, 4(sp)=outer_scope, 8(sp)=base_jmp_idx,
       12(sp)=slot_a_off, 16(sp)=num_fns_before, 20(sp)=slot_b_off */
    lw      t0, COMP_OFF_LOOP_DEPTH(s0)
    sw      t0, 0(sp)
    addi    t0, t0, 1
    sw      t0, COMP_OFF_LOOP_DEPTH(s0)
    lw      t0, COMP_OFF_CUR_SCOPE(s0)
    sw      t0, 4(sp)
    lw      t3, COMP_OFF_NUM_LOOP_JMPS(s0)
    sw      t3, 8(sp)
    lw      t3, COMP_OFF_NUM_FNS(s0)
    sw      t3, 16(sp)
    lw      t3, COMP_OFF_CODE_LEN(s0)
    sw      t3, 20(sp)              /* slot_b_off */

    lw      t1, COMP_OFF_SCOPES(s0)
    li      t2, CSCOPE_SIZE
    mul     t2, t0, t2
    add     t1, t1, t2
    lhu     a1, CSCOPE_OFF_IS_FUN(t1)
    andi    a1, a1, 1
    mv      a0, s0
    call    _parse_block
    lw      t0, 0(sp)
    sw      t0, COMP_OFF_LOOP_DEPTH(s0)
    bnez    a0, .Lpst_done

    /* If body has vars (slot_b == OP_PUSH_ENV) and no `fun`s, reuse one parked Env */
    li      t6, 0                   /* reused = 0 */
    lw      t0, COMP_OFF_NUM_FNS(s0)
    lw      t1, 16(sp)              /* num_fns_before */
    bne     t0, t1, .Lpw_no_reuse
    lw      t2, COMP_OFF_CODE_BUF(s0)
    lw      t3, 20(sp)              /* slot_b_off */
    add     t3, t2, t3
    lbu     t4, 0(t3)
    li      t5, OP_PUSH_ENV
    bne     t4, t5, .Lpw_no_reuse
    lbu     t4, 1(t3)               /* n_slots */
    lw      t5, 12(sp)              /* slot_a_off */
    add     t5, t2, t5
    li      t0, OP_ALLOC_ENV
    sb      t0, 0(t5)
    sb      t4, 1(t5)
    li      t0, OP_ENTER_ENV
    sb      t0, 0(t3)
    sb      zero, 1(t3)             /* OP_NOP */
    li      t6, 1                   /* reused = 1 */
.Lpw_no_reuse:
    sw      t6, 24(sp)              /* save reused flag */

    /* Backward jump to loop_top: rel = loop_top - (cur_len + 3) */
    lw      t0, COMP_OFF_CODE_LEN(s0)
    addi    t0, t0, 3
    sub     s3, s1, t0
    li      t1, -32768
    blt     s3, t1, .Lpst_oom
    mv      a0, s0
    li      a1, OP_JMP
    call    _emit_u8
    bnez    a0, .Lpst_done
    mv      a0, s0
    mv      a1, s3
    call    _emit_u16
    bnez    a0, .Lpst_done

    lw      s3, COMP_OFF_CODE_LEN(s0) /* break_cleanup */
    mv      a0, s0
    mv      a1, s2
    call    _patch_jmp
    bnez    a0, .Lpst_done

    lw      t0, 24(sp)              /* reused? */
    beqz    t0, .Lpw_patch_jmps
    mv      a0, s0
    li      a1, OP_POP              /* pop parked Env from vstack */
    call    _emit_u8
    bnez    a0, .Lpst_done

.Lpw_patch_jmps:
    /* Patch any break/continue jumps inside this while loop */
    mv      a0, s0
    lw      a1, 8(sp)               /* base_idx */
    mv      a2, s1                  /* cont_target = loop_top */
    mv      a3, s3                  /* break_target = break_cleanup */
    lw      a4, 4(sp)               /* outer_scope */
    call    _patch_loop_jmps
    j       .Lpst_done

/* --- forstmt: delegated to _parse_for --- */
.Lpst_for:
    mv      a0, s0
    call    _parse_for
    j       .Lpst_done

/* --- breakstmt / contstmt: 'break' ';' | 'continue' ';' --- */
.Lpst_break:
    li      s1, 1                   /* is_break = 1 */
    j       .Lpst_loop_ctl
.Lpst_continue:
    li      s1, 0                   /* is_break = 0 */
.Lpst_loop_ctl:
    lw      t0, COMP_OFF_LOOP_DEPTH(s0)
    beqz    t0, .Lpst_syn           /* break/continue outside loop -> ERR_SYNTAX */
    mv      a0, s0
    call    _p_advance              /* consume 'break' or 'continue' */
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, TOK_SEMI
    call    _p_expect
    bnez    a0, .Lpst_done

    /* Emit OP_POP_ENVS 0 + OP_JMP 0 (both patched when loop closes) */
    mv      a0, s0
    li      a1, OP_POP_ENVS
    call    _emit_u8
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, 0
    call    _emit_u8
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, OP_JMP
    call    _emit_jmp
    bnez    a1, .Lpst_err_a1

    lw      t0, COMP_OFF_NUM_LOOP_JMPS(s0)
    li      t1, COMP_MAX_LOOP_JMPS
    bgeu    t0, t1, .Lpst_oom
    lw      t2, COMP_OFF_LOOP_JMPS(s0)
    slli    t3, t0, 3
    add     t2, t2, t3
    sw      a0, CLJMP_OFF_JMP_OFF(t2)
    lw      t3, COMP_OFF_CUR_SCOPE(s0)
    sh      t3, CLJMP_OFF_FROM_SCOPE(t2)
    sh      s1, CLJMP_OFF_IS_BREAK(t2)
    addi    t0, t0, 1
    sw      t0, COMP_OFF_NUM_LOOP_JMPS(s0)
    li      a0, ITTY_ERR_OK
    j       .Lpst_done

/* --- exprstmt: expr ';'  |  idxassignstmt: postfix '[' expr ']' '=' expr ';' --- */
.Lpst_expr:
    mv      a0, s0
    call    _parse_expr
    bnez    a0, .Lpst_done
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_EQUAL
    beq     t0, t1, .Lpst_idx_assign
    mv      a0, s0
    li      a1, TOK_SEMI
    call    _p_expect
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, OP_POP
    call    _emit_u8
    j       .Lpst_done

.Lpst_idx_assign:
    /* Valid only if LHS ended with unparenthesized OP_INDEX_GET or OP_GET_FIELD */
    lw      t0, COMP_OFF_LAST_EXPR_KIND(s0)
    li      t1, EXPR_KIND_INDEX
    beq     t0, t1, .Lpst_do_idx_assign
    li      t1, EXPR_KIND_DOT
    beq     t0, t1, .Lpst_do_dot_assign
    li      t1, EXPR_KIND_DOT_ID
    bne     t0, t1, .Lpst_syn

    /* Bare-id dot assign (id.field = rhs): upgrade fixup to FIX_DOT_SET */
    lhu     t1, COMP_OFF_LAST_FIXUP_IDX(s0)
    lw      t2, COMP_OFF_FIXUPS(s0)
    li      t3, CFIX_SIZE
    mul     t1, t1, t3
    add     t2, t2, t1
    li      t3, FIX_DOT_SET
    sb      t3, CFIX_OFF_IS_ASSIGN(t2)

.Lpst_do_dot_assign:
    /* Rewind trailing 3-byte OP_GET_FIELD u16 (leaves map on vstack) */
    lhu     s1, COMP_OFF_LAST_FIELD_CSTR(s0)
    lw      t0, COMP_OFF_CODE_LEN(s0)
    addi    t0, t0, -3
    sw      t0, COMP_OFF_CODE_LEN(s0)
    sw      zero, COMP_OFF_LAST_EXPR_KIND(s0)

    mv      a0, s0
    call    _p_advance              /* consume '=' */
    bnez    a0, .Lpst_done
    mv      a0, s0
    call    _parse_expr             /* push rhs val */
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, TOK_SEMI
    call    _p_expect
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, OP_SET_FIELD
    call    _emit_u8
    bnez    a0, .Lpst_done
    mv      a0, s0
    mv      a1, s1
    call    _emit_u16
    j       .Lpst_done

.Lpst_do_idx_assign:
    /* Rewind trailing OP_INDEX_GET (leaves [container, key] on vstack) */
    lw      t0, COMP_OFF_CODE_LEN(s0)
    addi    t0, t0, -1
    sw      t0, COMP_OFF_CODE_LEN(s0)
    sw      zero, COMP_OFF_LAST_EXPR_KIND(s0)

    mv      a0, s0
    call    _p_advance              /* consume '=' */
    bnez    a0, .Lpst_done
    mv      a0, s0
    call    _parse_expr             /* push rhs val */
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, TOK_SEMI
    call    _p_expect
    bnez    a0, .Lpst_done
    mv      a0, s0
    li      a1, OP_INDEX_SET
    call    _emit_u8
    j       .Lpst_done

.Lpst_syn:
    li      a0, ITTY_ERR_SYNTAX
    j       .Lpst_done
.Lpst_oom:
    li      a0, ITTY_ERR_RESOURCE
    j       .Lpst_done
.Lpst_err_a1:
    mv      a0, a1
.Lpst_done:
    lw      t0, COMP_OFF_PARSE_DEPTH(s0)
    addi    t0, t0, -1
    sw      t0, COMP_OFF_PARSE_DEPTH(s0)
    j       .Lpst_ret
.Lpst_oom_no_dec:
    li      a0, ITTY_ERR_RESOURCE
.Lpst_ret:
    lw      s3, 28(sp)
    lw      s2, 32(sp)
    lw      s1, 36(sp)
    lw      s0, 40(sp)
    lw      ra, 44(sp)
    addi    sp, sp, 48
    ret
.size _parse_stmt, . - _parse_stmt


/* _parse_for_body(a0 = comp, a1 = v1_sym, a2 = v2_sym_or_none, a3 = slot_a_off)
 *   -> (a0 = err, a1 = body_scope if Env reused else -1)
 *   Parses `{ stmts }` for a `for` loop. If no `fun` expression appears
 *   anywhere inside the body (`num_fns_after == num_fns_before`), hoists
 *   `OP_PUSH_ENV` into `slot_a_off` so the loop reuses a single `Env` frame
 *   across iterations (emitting `OP_RESET_ENV` when extra body vars exist).
 */
.type   _parse_for_body, @function
_parse_for_body:
    addi    sp, sp, -48
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)
    sw      s3, 28(sp)
    sw      s4, 24(sp)
    sw      s5, 20(sp)
    sw      s6, 16(sp)
    sw      s7, 12(sp)

    mv      s0, a0                  /* comp */
    mv      s1, a1                  /* v1_sym */
    mv      s2, a2                  /* v2_sym or COMP_NONE */
    mv      s6, a3                  /* slot_a_off (2-byte OP_NOP pair before loop) */
    lw      s7, COMP_OFF_NUM_FNS(s0)/* num_fns_before */

    mv      a0, s0
    li      a1, TOK_LCURLY
    call    _p_expect
    bnez    a0, .Lpfb_ret

    /* Inherit in_fun (bit 0) and always set has_env (bit 1 = 0x02) */
    lw      t0, COMP_OFF_CUR_SCOPE(s0)
    lw      t1, COMP_OFF_SCOPES(s0)
    li      t2, CSCOPE_SIZE
    mul     t2, t0, t2
    add     t1, t1, t2
    lhu     a1, CSCOPE_OFF_IS_FUN(t1)
    andi    a1, a1, 1
    ori     a1, a1, 2
    mv      a0, s0
    call    _scope_push
    bnez    a1, .Lpfb_err_a1
    mv      s3, a0                  /* body_scope */

    lw      s4, COMP_OFF_CODE_LEN(s0) /* slot_b_off (OP_PUSH_ENV) */
    mv      a0, s0; li a1, OP_PUSH_ENV; call _emit_u8; bnez a0, .Lpfb_ret
    mv      a0, s0; li a1, 0;           call _emit_u8; bnez a0, .Lpfb_ret

    mv      a0, s0; mv a1, s1; call _scope_add_var; bnez a1, .Lpfb_err_a1
    li      t0, COMP_NONE
    beq     s2, t0, .Lpfb_init1
    mv      a0, s0; mv a1, s2; call _scope_add_var; bnez a1, .Lpfb_err_a1
    mv      a0, s0; li a1, OP_INIT_LOCAL; call _emit_u8; bnez a0, .Lpfb_ret
    mv      a0, s0; li a1, 1;             call _emit_u8; bnez a0, .Lpfb_ret
.Lpfb_init1:
    mv      a0, s0; li a1, OP_INIT_LOCAL; call _emit_u8; bnez a0, .Lpfb_ret
    mv      a0, s0; li a1, 0;             call _emit_u8; bnez a0, .Lpfb_ret

    lw      s5, COMP_OFF_LOOP_DEPTH(s0)
    addi    t0, s5, 1
    sw      t0, COMP_OFF_LOOP_DEPTH(s0)
    mv      a0, s0
    li      a1, TOK_RCURLY
    call    _parse_stmts
    sw      s5, COMP_OFF_LOOP_DEPTH(s0)
    bnez    a0, .Lpfb_ret

    mv      a0, s0
    li      a1, TOK_RCURLY
    call    _p_expect
    bnez    a0, .Lpfb_ret

    /* Read var_count and pop scope */
    lw      t0, COMP_OFF_SCOPES(s0)
    li      t1, CSCOPE_SIZE
    mul     t1, s3, t1
    add     t0, t0, t1
    lhu     t2, CSCOPE_OFF_VAR_COUNT(t0)
    lhu     t3, CSCOPE_OFF_PARENT(t0)
    sw      t3, COMP_OFF_CUR_SCOPE(s0)
    li      t4, 255
    bgtu    t2, t4, .Lpfb_oom

    /* Check if any `fun` expression appeared inside this loop body */
    lw      t5, COMP_OFF_NUM_FNS(s0)
    bne     t5, s7, .Lpfb_per_iter

    /* Closure-free: hoist OP_PUSH_ENV to slot_a_off, patch slot_b_off to OP_RESET_ENV or OP_NOP */
    lw      t4, COMP_OFF_CODE_BUF(s0)
    add     t5, t4, s6              /* &code_buf[slot_a_off] */
    li      t6, OP_PUSH_ENV
    sb      t6, 0(t5)
    sb      t2, 1(t5)

    /* num_loop_vars = 1 if v2_sym == COMP_NONE else 2 */
    li      t0, COMP_NONE
    li      t1, 1
    beq     s2, t0, .Lpfb_chk_reset
    li      t1, 2
.Lpfb_chk_reset:
    add     t5, t4, s4              /* &code_buf[slot_b_off] */
    li      t6, OP_NOP
    bleu    t2, t1, .Lpfb_patch_b   /* only loop vars -> OP_INIT_LOCAL overwrites all */
    li      t6, OP_RESET_ENV        /* extra body vars -> reset slots to VAL_UNINIT */
.Lpfb_patch_b:
    sb      t6, 0(t5)
    sb      zero, 1(t5)             /* OP_NOP */
    li      a0, ITTY_ERR_OK
    mv      a1, s3                  /* return body_scope (reused!) */
    j       .Lpfb_ret

.Lpfb_per_iter:
    lw      t4, COMP_OFF_CODE_BUF(s0)
    add     t4, t4, s4
    sb      t2, 1(t4)
    mv      a0, s0
    li      a1, OP_POP_ENV
    call    _emit_u8
    li      a1, -1                  /* not reused */
    j       .Lpfb_ret

.Lpfb_oom:
    li      a0, ITTY_ERR_RESOURCE
    j       .Lpfb_ret
.Lpfb_err_a1:
    mv      a0, a1
.Lpfb_ret:
    lw      s7, 12(sp)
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
.size _parse_for_body, . - _parse_for_body


/* _parse_for(a0 = comp) -> a0 = err */
.type   _parse_for, @function
_parse_for:
    addi    sp, sp, -48
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)
    sw      s3, 28(sp)
    sw      s4, 24(sp)
    sw      s5, 20(sp)
    sw      s6, 16(sp)
    sw      s7, 12(sp)

    mv      s0, a0                  /* comp */
    lw      s6, COMP_OFF_CUR_SCOPE(s0)    /* outer_scope */
    lw      s7, COMP_OFF_NUM_LOOP_JMPS(s0)/* base_jmp_idx */

    mv      a0, s0; call _p_advance; bnez a0, .Lpf_ret  /* consume 'for' */
    mv      a0, s0; li a1, TOK_LPAREN; call _p_expect; bnez a0, .Lpf_ret

    /* First loop variable */
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_ID
    bne     t0, t1, .Lpf_syn
    mv      a0, s0
    lw      a1, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_VAL)(s0)
    lw      a2, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LEN)(s0)
    call    comp_intern_sym
    bnez    a1, .Lpf_err_a1
    mv      s1, a0                  /* v1_sym */
    mv      a0, s0; call _p_advance; bnez a0, .Lpf_ret

    /* Optional second loop variable: ',' id */
    li      s2, COMP_NONE           /* v2_sym */
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_COMMA
    bne     t0, t1, .Lpf_in
    mv      a0, s0; call _p_advance; bnez a0, .Lpf_ret
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_ID
    bne     t0, t1, .Lpf_syn
    mv      a0, s0
    lw      a1, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_VAL)(s0)
    lw      a2, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LEN)(s0)
    call    comp_intern_sym
    bnez    a1, .Lpf_err_a1
    mv      s2, a0                  /* v2_sym */
    mv      a0, s0; call _p_advance; bnez a0, .Lpf_ret

.Lpf_in:
    mv      a0, s0; li a1, TOK_KW_IN; call _p_expect; bnez a0, .Lpf_ret
    mv      a0, s0; call _parse_expr; bnez a0, .Lpf_ret

    /* Range form if 1-var and next token is '..' */
    li      t0, COMP_NONE
    bne     s2, t0, .Lpf_iter
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_DOTDOT
    bne     t0, t1, .Lpf_iter

    /* --- Range form: m..M [by s] --- */
    mv      a0, s0; call _p_advance; bnez a0, .Lpf_ret  /* consume '..' */
    mv      a0, s0; call _parse_expr; bnez a0, .Lpf_ret /* push M */
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_KW_BY
    bne     t0, t1, .Lpf_def_step
    mv      a0, s0; call _p_advance; bnez a0, .Lpf_ret  /* consume 'by' */
    mv      a0, s0; call _parse_expr; bnez a0, .Lpf_ret /* push s */
    j       .Lpf_range_rparen
.Lpf_def_step:
    mv      a0, s0; li a1, OP_CONST_I8; call _emit_u8; bnez a0, .Lpf_ret
    mv      a0, s0; li a1, 1;           call _emit_u8; bnez a0, .Lpf_ret
.Lpf_range_rparen:
    mv      a0, s0; li a1, TOK_RPAREN; call _p_expect; bnez a0, .Lpf_ret

    /* Reserve 2-byte slot A before OP_FOR_RANGE_INIT for hoisted OP_PUSH_ENV */
    lw      t0, COMP_OFF_CODE_LEN(s0)
    sw      t0, 0(sp)               /* slot_a_off */
    mv      a0, s0; li a1, OP_NOP; call _emit_u8; bnez a0, .Lpf_ret
    mv      a0, s0; li a1, OP_NOP; call _emit_u8; bnez a0, .Lpf_ret

    mv      a0, s0; li a1, OP_FOR_RANGE_INIT; call _emit_jmp; bnez a1, .Lpf_err_a1
    mv      s3, a0                  /* j_init_exit */
    lw      s4, COMP_OFF_CODE_LEN(s0) /* loop_top */

    mv      a0, s0; mv a1, s1; mv a2, s2; lw a3, 0(sp)
    call    _parse_for_body
    bnez    a0, .Lpf_ret
    sw      a1, 4(sp)               /* reused body_scope or -1 */

    lw      s5, COMP_OFF_CODE_LEN(s0) /* loop_step (continue target) */
    addi    t0, s5, 3
    sub     t1, s4, t0              /* rel = loop_top - (loop_step + 3) */
    li      t2, -32768
    blt     t1, t2, .Lpf_oom
    mv      s4, t1                  /* save rel */
    mv      a0, s0; li a1, OP_FOR_RANGE_STEP; call _emit_u8; bnez a0, .Lpf_ret
    mv      a0, s0; mv a1, s4;                call _emit_u16; bnez a0, .Lpf_ret

    lw      s4, COMP_OFF_CODE_LEN(s0) /* break_cleanup */
    mv      a0, s0; mv a1, s3; call _patch_jmp; bnez a0, .Lpf_ret
    lw      t0, 4(sp)
    bltz    t0, .Lpf_range_pops
    mv      s6, t0                  /* reused: break/continue stop at body_scope */
    mv      a0, s0; li a1, OP_POP_ENV; call _emit_u8; bnez a0, .Lpf_ret
.Lpf_range_pops:
    mv      a0, s0; li a1, OP_POP; call _emit_u8; bnez a0, .Lpf_ret
    mv      a0, s0; li a1, OP_POP; call _emit_u8; bnez a0, .Lpf_ret
    mv      a0, s0; li a1, OP_POP; call _emit_u8; bnez a0, .Lpf_ret

    mv      a0, s0
    mv      a1, s7                  /* base_idx */
    mv      a2, s5                  /* cont_target = loop_step */
    mv      a3, s4                  /* break_target = break_cleanup */
    mv      a4, s6                  /* target scope (outer_scope or body_scope) */
    call    _patch_loop_jmps
    j       .Lpf_ret

    /* --- Container / Generator form --- */
.Lpf_iter:
    mv      a0, s0; li a1, TOK_RPAREN; call _p_expect; bnez a0, .Lpf_ret
    mv      a0, s0; li a1, OP_CONST_I8; call _emit_u8; bnez a0, .Lpf_ret
    mv      a0, s0; li a1, 0;           call _emit_u8; bnez a0, .Lpf_ret

    /* Reserve 2-byte slot A before OP_FOR_ITER_NEXT for hoisted OP_PUSH_ENV */
    lw      t0, COMP_OFF_CODE_LEN(s0)
    sw      t0, 0(sp)               /* slot_a_off */
    mv      a0, s0; li a1, OP_NOP; call _emit_u8; bnez a0, .Lpf_ret
    mv      a0, s0; li a1, OP_NOP; call _emit_u8; bnez a0, .Lpf_ret

    lw      s4, COMP_OFF_CODE_LEN(s0) /* loop_step (continue target) */
    mv      a0, s0; li a1, OP_FOR_ITER_NEXT; call _emit_u8; bnez a0, .Lpf_ret
    lw      s3, COMP_OFF_CODE_LEN(s0) /* j_iter_exit = offset of flags byte (s16 at +1/+2) */
    li      t0, COMP_NONE
    sub     a1, s2, t0
    snez    a1, a1                  /* flags: 0 = 1-var, 1 = 2-var */
    mv      a0, s0; call _emit_u8;  bnez a0, .Lpf_ret
    mv      a0, s0; li a1, 0; call _emit_u16; bnez a0, .Lpf_ret

    li      s5, -1                  /* j_gen_exit (-1 if 2-var) */
    li      t0, COMP_NONE
    bne     s2, t0, .Lpf_iter_body
    mv      a0, s0; li a1, OP_FOR_GEN_CHECK; call _emit_jmp; bnez a1, .Lpf_err_a1
    mv      s5, a0                  /* j_gen_exit */

.Lpf_iter_body:
    mv      a0, s0; mv a1, s1; mv a2, s2; lw a3, 0(sp)
    call    _parse_for_body
    bnez    a0, .Lpf_ret
    sw      a1, 4(sp)               /* reused body_scope or -1 */

    /* Backward OP_JMP to loop_step */
    lw      t0, COMP_OFF_CODE_LEN(s0)
    addi    t0, t0, 3
    sub     s1, s4, t0
    li      t1, -32768
    blt     s1, t1, .Lpf_oom
    mv      a0, s0; li a1, OP_JMP; call _emit_u8;  bnez a0, .Lpf_ret
    mv      a0, s0; mv a1, s1;     call _emit_u16; bnez a0, .Lpf_ret

    lw      s1, COMP_OFF_CODE_LEN(s0) /* break_cleanup */
    mv      a0, s0; mv a1, s3; call _patch_jmp; bnez a0, .Lpf_ret
    bltz    s5, .Lpf_iter_env_pop
    mv      a0, s0; mv a1, s5; call _patch_jmp; bnez a0, .Lpf_ret
.Lpf_iter_env_pop:
    lw      t0, 4(sp)
    bltz    t0, .Lpf_iter_pops
    mv      s6, t0                  /* reused: break/continue stop at body_scope */
    mv      a0, s0; li a1, OP_POP_ENV; call _emit_u8; bnez a0, .Lpf_ret
.Lpf_iter_pops:
    mv      a0, s0; li a1, OP_POP; call _emit_u8; bnez a0, .Lpf_ret
    mv      a0, s0; li a1, OP_POP; call _emit_u8; bnez a0, .Lpf_ret

    mv      a0, s0
    mv      a1, s7                  /* base_idx */
    mv      a2, s4                  /* cont_target = loop_step */
    mv      a3, s1                  /* break_target = break_cleanup */
    mv      a4, s6                  /* target scope (outer_scope or body_scope) */
    call    _patch_loop_jmps
    j       .Lpf_ret

.Lpf_syn:
    li      a0, ITTY_ERR_SYNTAX
    j       .Lpf_ret
.Lpf_oom:
    li      a0, ITTY_ERR_RESOURCE
    j       .Lpf_ret
.Lpf_err_a1:
    mv      a0, a1
.Lpf_ret:
    lw      s7, 12(sp)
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
.size _parse_for, . - _parse_for


/* _emit_int_val(a0 = comp, a1 = tagged_fixnum) -> a0 = err */
.type   _emit_int_val, @function
_emit_int_val:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    mv      s0, a0
    mv      s1, a1

    srai    t0, s1, 1               /* raw 31-bit value */
    li      t1, -128
    blt     t0, t1, .Leiv_pool
    li      t1, 127
    bgt     t0, t1, .Leiv_pool

    mv      a0, s0
    li      a1, OP_CONST_I8
    call    _emit_u8
    bnez    a0, .Leiv_ret
    mv      a0, s0
    srai    a1, s1, 1
    call    _emit_u8
    j       .Leiv_ret

.Leiv_pool:
    lw      t0, COMP_OFF_NUM_CINTS(s0)
    li      t1, COMP_MAX_CINTS
    bgeu    t0, t1, .Leiv_oom
    lw      t2, COMP_OFF_CINTS(s0)
    slli    t3, t0, 2
    add     t2, t2, t3
    sw      s1, 0(t2)
    addi    t3, t0, 1
    sw      t3, COMP_OFF_NUM_CINTS(s0)
    mv      s1, t0                  /* cint idx */
    mv      a0, s0
    li      a1, OP_CONST_INT
    call    _emit_u8
    bnez    a0, .Leiv_ret
    mv      a0, s0
    mv      a1, s1
    call    _emit_u16
    j       .Leiv_ret

.Leiv_oom:
    li      a0, ITTY_ERR_RESOURCE
.Leiv_ret:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _emit_int_val, . - _emit_int_val


/* ----------------------------------------------------------------------------
 * Operator Precedence Hierarchy:
 *   _parse_expr -> _parse_or -> _parse_and -> _parse_eq -> _parse_cmp
 *               -> _parse_add -> _parse_mul -> _parse_unary -> _parse_postfix
 * ---------------------------------------------------------------------------- */

/* _parse_expr(a0 = comp) -> a0 = err */
.type   _parse_expr, @function
_parse_expr:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    mv      s0, a0
    lw      t0, COMP_OFF_PARSE_DEPTH(s0)
    addi    t0, t0, 1
    li      t1, COMP_MAX_PARSE_DEPTH
    bgtu    t0, t1, .Lpe_oom
    sw      t0, COMP_OFF_PARSE_DEPTH(s0)
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LINE)(s0)
    sw      t0, COMP_OFF_EMIT_LINE(s0)

    mv      a0, s0
    call    _parse_or

    lw      t0, COMP_OFF_PARSE_DEPTH(s0)
    addi    t0, t0, -1
    sw      t0, COMP_OFF_PARSE_DEPTH(s0)
    j       .Lpe_ret
.Lpe_oom:
    li      a0, ITTY_ERR_RESOURCE
.Lpe_ret:
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _parse_expr, . - _parse_expr

/* _parse_or: and_expr { '||' and_expr } (short-circuit) */
.type   _parse_or, @function
_parse_or:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    mv      s0, a0

    call    _parse_and
    bnez    a0, .Lpor_ret
.Lpor_loop:
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_OROR
    bne     t0, t1, .Lpor_ok
    mv      a0, s0; call _p_advance; bnez a0, .Lpor_ret

    /* if lhs == false -> try_b; else push true; jmp end */
    mv      a0, s0; li a1, OP_JMP_IF_FALSE; call _emit_jmp; bnez a1, .Lpor_ea1
    mv      s1, a0                  /* j_try_b */
    mv      a0, s0; li a1, OP_CONST_TRUE; call _emit_u8; bnez a0, .Lpor_ret
    mv      a0, s0; li a1, OP_JMP;      call _emit_jmp; bnez a1, .Lpor_ea1
    mv      s2, a0                  /* j_end1 */

    mv      a0, s0; mv a1, s1; call _patch_jmp; bnez a0, .Lpor_ret
    mv      a0, s0; call _parse_and; bnez a0, .Lpor_ret

    mv      a0, s0; li a1, OP_JMP_IF_FALSE; call _emit_jmp; bnez a1, .Lpor_ea1
    mv      s1, a0                  /* j_false */
    mv      a0, s0; li a1, OP_CONST_TRUE; call _emit_u8; bnez a0, .Lpor_ret
    mv      a0, s0; li a1, OP_JMP;      call _emit_jmp; bnez a1, .Lpor_ea1
    mv      s3, a0                  /* j_end2 */

    mv      a0, s0; mv a1, s1; call _patch_jmp; bnez a0, .Lpor_ret
    mv      a0, s0; li a1, OP_CONST_FALSE; call _emit_u8; bnez a0, .Lpor_ret

    mv      a0, s0; mv a1, s2; call _patch_jmp; bnez a0, .Lpor_ret
    mv      a0, s0; mv a1, s3; call _patch_jmp; bnez a0, .Lpor_ret
    j       .Lpor_loop
.Lpor_ok:
    li      a0, ITTY_ERR_OK
    j       .Lpor_ret
.Lpor_ea1:
    mv      a0, a1
.Lpor_ret:
    lw      s3, 12(sp); lw s2, 16(sp); lw s1, 20(sp); lw s0, 24(sp); lw ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _parse_or, . - _parse_or

/* _parse_and: eq_expr { '&&' eq_expr } (short-circuit) */
.type   _parse_and, @function
_parse_and:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    mv      s0, a0

    call    _parse_eq
    bnez    a0, .Lpand_ret
.Lpand_loop:
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_ANDAND
    bne     t0, t1, .Lpand_ok
    mv      a0, s0; call _p_advance; bnez a0, .Lpand_ret

    /* if lhs == false -> false; eval rhs; if rhs == false -> false; push true; jmp end; false: push false */
    mv      a0, s0; li a1, OP_JMP_IF_FALSE; call _emit_jmp; bnez a1, .Lpand_ea1
    mv      s1, a0                  /* j_false1 */
    mv      a0, s0; call _parse_eq; bnez a0, .Lpand_ret
    mv      a0, s0; li a1, OP_JMP_IF_FALSE; call _emit_jmp; bnez a1, .Lpand_ea1
    mv      s2, a0                  /* j_false2 */
    mv      a0, s0; li a1, OP_CONST_TRUE; call _emit_u8; bnez a0, .Lpand_ret
    mv      a0, s0; li a1, OP_JMP;      call _emit_jmp; bnez a1, .Lpand_ea1
    mv      s3, a0                  /* j_end */

    mv      a0, s0; mv a1, s1; call _patch_jmp; bnez a0, .Lpand_ret
    mv      a0, s0; mv a1, s2; call _patch_jmp; bnez a0, .Lpand_ret
    mv      a0, s0; li a1, OP_CONST_FALSE; call _emit_u8; bnez a0, .Lpand_ret
    mv      a0, s0; mv a1, s3; call _patch_jmp; bnez a0, .Lpand_ret
    j       .Lpand_loop
.Lpand_ok:
    li      a0, ITTY_ERR_OK
    j       .Lpand_ret
.Lpand_ea1:
    mv      a0, a1
.Lpand_ret:
    lw      s3, 12(sp); lw s2, 16(sp); lw s1, 20(sp); lw s0, 24(sp); lw ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _parse_and, . - _parse_and

/* _parse_eq: cmp_expr { ('==' | '!=') cmp_expr } */
.type   _parse_eq, @function
_parse_eq:
    addi    sp, sp, -16
    sw      ra, 12(sp); sw s0, 8(sp); sw s1, 4(sp)
    mv      s0, a0
    call    _parse_cmp
    bnez    a0, .Lpeq_ret
.Lpeq_loop:
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_EQEQ; li s1, ITTY_BI_EQ; beq t0, t1, .Lpeq_go
    li      t1, TOK_NEQ;  li s1, ITTY_BI_NE; beq t0, t1, .Lpeq_go
    li      a0, ITTY_ERR_OK
    j       .Lpeq_ret
.Lpeq_go:
    mv      a0, s0; call _p_advance; bnez a0, .Lpeq_ret
    mv      a0, s0; call _parse_cmp; bnez a0, .Lpeq_ret
    mv      a0, s0; li a1, OP_BINOP; call _emit_u8; bnez a0, .Lpeq_ret
    mv      a0, s0; mv a1, s1;       call _emit_u8; bnez a0, .Lpeq_ret
    j       .Lpeq_loop
.Lpeq_ret:
    lw      s1, 4(sp); lw s0, 8(sp); lw ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _parse_eq, . - _parse_eq

/* _parse_cmp: add_expr { ('<' | '<=' | '>' | '>=') add_expr } */
.type   _parse_cmp, @function
_parse_cmp:
    addi    sp, sp, -16
    sw      ra, 12(sp); sw s0, 8(sp); sw s1, 4(sp)
    mv      s0, a0
    call    _parse_add
    bnez    a0, .Lpcmp_ret
.Lpcmp_loop:
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_LT; li s1, ITTY_BI_LT; beq t0, t1, .Lpcmp_go
    li      t1, TOK_LE; li s1, ITTY_BI_LE; beq t0, t1, .Lpcmp_go
    li      t1, TOK_GT; li s1, ITTY_BI_GT; beq t0, t1, .Lpcmp_go
    li      t1, TOK_GE; li s1, ITTY_BI_GE; beq t0, t1, .Lpcmp_go
    li      a0, ITTY_ERR_OK
    j       .Lpcmp_ret
.Lpcmp_go:
    mv      a0, s0; call _p_advance; bnez a0, .Lpcmp_ret
    mv      a0, s0; call _parse_add; bnez a0, .Lpcmp_ret
    mv      a0, s0; li a1, OP_BINOP; call _emit_u8; bnez a0, .Lpcmp_ret
    mv      a0, s0; mv a1, s1;       call _emit_u8; bnez a0, .Lpcmp_ret
    j       .Lpcmp_loop
.Lpcmp_ret:
    lw      s1, 4(sp); lw s0, 8(sp); lw ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _parse_cmp, . - _parse_cmp

/* _parse_add: mul_expr { ('+' | '-') mul_expr } */
.type   _parse_add, @function
_parse_add:
    addi    sp, sp, -16
    sw      ra, 12(sp); sw s0, 8(sp); sw s1, 4(sp)
    mv      s0, a0
    call    _parse_mul
    bnez    a0, .Lpadd_ret
.Lpadd_loop:
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_PLUS;  li s1, ITTY_BI_ADD; beq t0, t1, .Lpadd_go
    li      t1, TOK_MINUS; li s1, ITTY_BI_SUB; beq t0, t1, .Lpadd_go
    li      a0, ITTY_ERR_OK
    j       .Lpadd_ret
.Lpadd_go:
    mv      a0, s0; call _p_advance; bnez a0, .Lpadd_ret
    mv      a0, s0; call _parse_mul; bnez a0, .Lpadd_ret
    mv      a0, s0; li a1, OP_BINOP; call _emit_u8; bnez a0, .Lpadd_ret
    mv      a0, s0; mv a1, s1;       call _emit_u8; bnez a0, .Lpadd_ret
    j       .Lpadd_loop
.Lpadd_ret:
    lw      s1, 4(sp); lw s0, 8(sp); lw ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _parse_add, . - _parse_add

/* _parse_mul: unary_expr { ('*' | '/' | '%') unary_expr } */
.type   _parse_mul, @function
_parse_mul:
    addi    sp, sp, -16
    sw      ra, 12(sp); sw s0, 8(sp); sw s1, 4(sp)
    mv      s0, a0
    call    _parse_unary
    bnez    a0, .Lpmul_ret
.Lpmul_loop:
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_STAR;    li s1, ITTY_BI_MUL; beq t0, t1, .Lpmul_go
    li      t1, TOK_SLASH;   li s1, ITTY_BI_DIV; beq t0, t1, .Lpmul_go
    li      t1, TOK_PERCENT; li s1, ITTY_BI_MOD; beq t0, t1, .Lpmul_go
    li      a0, ITTY_ERR_OK
    j       .Lpmul_ret
.Lpmul_go:
    mv      a0, s0; call _p_advance;   bnez a0, .Lpmul_ret
    mv      a0, s0; call _parse_unary; bnez a0, .Lpmul_ret
    mv      a0, s0; li a1, OP_BINOP; call _emit_u8; bnez a0, .Lpmul_ret
    mv      a0, s0; mv a1, s1;       call _emit_u8; bnez a0, .Lpmul_ret
    j       .Lpmul_loop
.Lpmul_ret:
    lw      s1, 4(sp); lw s0, 8(sp); lw ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _parse_mul, . - _parse_mul

/* _parse_unary: ('-' | '!') unary_expr | postfix_expr */
.type   _parse_unary, @function
_parse_unary:
    addi    sp, sp, -16
    sw      ra, 12(sp); sw s0, 8(sp); sw s1, 4(sp)
    mv      s0, a0
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_MINUS
    beq     t0, t1, .Lpun_neg
    li      t1, TOK_BANG
    beq     t0, t1, .Lpun_not
    call    _parse_postfix
    j       .Lpun_ret

.Lpun_neg:
    /* Guard deep unary chains like -----... */
    lw      t0, COMP_OFF_PARSE_DEPTH(s0)
    addi    t0, t0, 1
    li      t1, COMP_MAX_PARSE_DEPTH
    bgtu    t0, t1, .Lpun_oom
    sw      t0, COMP_OFF_PARSE_DEPTH(s0)

    mv      a0, s0; call _p_advance; bnez a0, .Lpun_dec_ret
    /* Special case: unary '-' immediately before 1073741824 (len == 1) -> ITTY_FIX_MIN */
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_INT
    bne     t0, t1, .Lpun_neg_gen
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LEN)(s0)
    beqz    t0, .Lpun_neg_gen
    mv      a0, s0; call _p_advance; bnez a0, .Lpun_dec_ret
    mv      a0, s0; li a1, ITTY_FIX_MIN; call _emit_int_val
    j       .Lpun_dec_ret

.Lpun_neg_gen:
    mv      a0, s0; call _parse_unary; bnez a0, .Lpun_dec_ret
    mv      a0, s0; li a1, OP_UNOP;     call _emit_u8; bnez a0, .Lpun_dec_ret
    mv      a0, s0; li a1, ITTY_BI_NEG; call _emit_u8
    j       .Lpun_dec_ret

.Lpun_not:
    lw      t0, COMP_OFF_PARSE_DEPTH(s0)
    addi    t0, t0, 1
    li      t1, COMP_MAX_PARSE_DEPTH
    bgtu    t0, t1, .Lpun_oom
    sw      t0, COMP_OFF_PARSE_DEPTH(s0)

    mv      a0, s0; call _p_advance;   bnez a0, .Lpun_dec_ret
    mv      a0, s0; call _parse_unary; bnez a0, .Lpun_dec_ret
    mv      a0, s0; li a1, OP_UNOP;     call _emit_u8; bnez a0, .Lpun_dec_ret
    mv      a0, s0; li a1, ITTY_BI_NOT; call _emit_u8
    j       .Lpun_dec_ret

.Lpun_dec_ret:
    lw      t0, COMP_OFF_PARSE_DEPTH(s0)
    addi    t0, t0, -1
    sw      t0, COMP_OFF_PARSE_DEPTH(s0)
    j       .Lpun_ret
.Lpun_oom:
    li      a0, ITTY_ERR_RESOURCE
.Lpun_ret:
    lw      s1, 4(sp); lw s0, 8(sp); lw ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _parse_unary, . - _parse_unary


/* _add_cstr(a0 = comp, a1 = ptr, a2 = len) -> (a0 = cstr_idx, a1 = err)
 *   Deduplicates against existing constant-pool strings before appending.
 */
.type   _add_cstr, @function
_add_cstr:
    lw      t0, COMP_OFF_NUM_CSTRS(a0)
    lw      t1, COMP_OFF_CSTRS(a0)
    lw      t2, COMP_OFF_STR_DATA(a0)
    li      t3, 0                   /* i = 0 */
.Lacs_dedup:
    bgeu    t3, t0, .Lacs_new
    slli    t4, t3, 3
    add     t4, t1, t4              /* &cstrs[i] */
    lw      t5, ITBC_STR_OFF_LEN(t4)
    bne     t5, a2, .Lacs_next
    lw      t5, ITBC_STR_OFF_DATA_OFF(t4)
    add     t5, t2, t5              /* existing ptr */
    mv      t6, a1                  /* new ptr */
    add     a3, a1, a2              /* new end */
.Lacs_cmp:
    bgeu    t6, a3, .Lacs_hit
    lbu     a4, 0(t5)
    lbu     a5, 0(t6)
    bne     a4, a5, .Lacs_next
    addi    t5, t5, 1
    addi    t6, t6, 1
    j       .Lacs_cmp
.Lacs_next:
    addi    t3, t3, 1
    j       .Lacs_dedup
.Lacs_hit:
    mv      a0, t3
    li      a1, ITTY_ERR_OK
    ret

.Lacs_new:
    li      t4, COMP_MAX_CSTRS
    bgeu    t0, t4, .Lacs_oom
    lw      t3, COMP_OFF_STR_DATA_LEN(a0)
    lw      t4, COMP_OFF_STR_DATA_CAP(a0)
    sub     t5, t4, t3
    bltu    t5, a2, .Lacs_oom

    add     t4, t2, t3              /* dst */
    mv      t5, a1                  /* src */
    add     t6, a1, a2              /* src_end */
.Lacs_cpy:
    bgeu    t5, t6, .Lacs_cpy_done
    lbu     a3, 0(t5)
    sb      a3, 0(t4)
    addi    t5, t5, 1
    addi    t4, t4, 1
    j       .Lacs_cpy
.Lacs_cpy_done:
    add     t4, t3, a2
    sw      t4, COMP_OFF_STR_DATA_LEN(a0)

    slli    t5, t0, 3
    add     t4, t1, t5              /* &cstrs[t0] */
    sw      t3, ITBC_STR_OFF_DATA_OFF(t4)
    sw      a2, ITBC_STR_OFF_LEN(t4)
    addi    t5, t0, 1
    sw      t5, COMP_OFF_NUM_CSTRS(a0)
    mv      a0, t0
    li      a1, ITTY_ERR_OK
    ret
.Lacs_oom:
    li      a0, 0
    li      a1, ITTY_ERR_RESOURCE
    ret
.size _add_cstr, . - _add_cstr


/* _parse_postfix(a0 = comp) -> a0 = err */
.type   _parse_postfix, @function
_parse_postfix:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)

    mv      s0, a0

    /* Primary expression */
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_LPAREN
    beq     t0, t1, .Lpex_paren
    li      t1, TOK_ID
    beq     t0, t1, .Lpex_id
    li      t1, TOK_INT
    beq     t0, t1, .Lpex_int
    li      t1, TOK_STR
    beq     t0, t1, .Lpex_str
    li      t1, TOK_KW_TRUE
    beq     t0, t1, .Lpex_true
    li      t1, TOK_KW_FALSE
    beq     t0, t1, .Lpex_false
    li      t1, TOK_KW_NULL
    beq     t0, t1, .Lpex_null
    li      t1, TOK_KW_FUN
    beq     t0, t1, .Lpex_fun
    li      a0, ITTY_ERR_SYNTAX
    j       .Lpex_ret

.Lpex_paren:
    mv      a0, s0; call _p_advance; bnez a0, .Lpex_ret
    mv      a0, s0; call _parse_expr; bnez a0, .Lpex_ret
    mv      a0, s0; li a1, TOK_RPAREN; call _p_expect; bnez a0, .Lpex_ret
    sw      zero, COMP_OFF_LAST_EXPR_KIND(s0)
    j       .Lpex_calls

.Lpex_id:
    mv      a0, s0
    lw      a1, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_VAL)(s0)
    lw      a2, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LEN)(s0)
    call    comp_intern_sym
    bnez    a1, .Lpex_err_a1
    lw      s1, COMP_OFF_NUM_FIXUPS(s0) /* fixup idx to be created */
    mv      a1, a0
    mv      a0, s0
    li      a2, FIX_GET
    call    _emit_unres
    bnez    a0, .Lpex_ret
    mv      a0, s0
    call    _p_advance
    bnez    a0, .Lpex_ret
    li      t0, EXPR_KIND_ID
    sw      t0, COMP_OFF_LAST_EXPR_KIND(s0)
    sh      s1, COMP_OFF_LAST_FIXUP_IDX(s0)
    j       .Lpex_calls

.Lpex_int:
    /* Reject bare 1073741824 (len == 1) without preceding unary '-' -> ERR_LEX */
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LEN)(s0)
    bnez    t0, .Lpex_err_lex
    lw      s1, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_VAL)(s0)
    mv      a0, s0
    call    _p_advance
    bnez    a0, .Lpex_ret
    mv      a0, s0
    mv      a1, s1
    call    _emit_int_val
    bnez    a0, .Lpex_ret
    j       .Lpex_calls

.Lpex_str:
    mv      a0, s0
    lw      a1, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_VAL)(s0)
    lw      a2, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LEN)(s0)
    call    _add_cstr
    bnez    a1, .Lpex_err_a1
    mv      s1, a0                  /* cstr idx */

    mv      a0, s0
    call    _p_advance
    bnez    a0, .Lpex_done
    mv      a0, s0
    li      a1, OP_CONST_STR
    call    _emit_u8
    bnez    a0, .Lpex_done
    mv      a0, s0
    mv      a1, s1
    call    _emit_u16
    bnez    a0, .Lpex_done
    j       .Lpex_calls

.Lpex_true:
    li      s1, OP_CONST_TRUE
    j       .Lpex_imm
.Lpex_false:
    li      s1, OP_CONST_FALSE
    j       .Lpex_imm
.Lpex_null:
    li      s1, OP_CONST_NULL
.Lpex_imm:
    mv      a0, s0
    call    _p_advance
    bnez    a0, .Lpex_ret
    mv      a0, s0
    mv      a1, s1
    call    _emit_u8
    bnez    a0, .Lpex_ret
    sw      zero, COMP_OFF_LAST_EXPR_KIND(s0)
    j       .Lpex_calls

/* --- funexpr: 'fun' '(' [id {',' id}] ')' '{' stmts '}' --- */
.Lpex_fun:
    mv      a0, s0
    call    _p_advance              /* consume 'fun' */
    bnez    a0, .Lpex_done
    mv      a0, s0
    li      a1, TOK_LPAREN
    call    _p_expect
    bnez    a0, .Lpex_done

    /* Jump over function body */
    mv      a0, s0
    li      a1, OP_JMP
    call    _emit_jmp
    bnez    a1, .Lpex_err_a1
    mv      s1, a0                  /* j_over */

    /* Push function scope (in_fun = 1, has_env = 1 -> flags = 3) */
    mv      a0, s0
    li      a1, 3
    call    _scope_push
    bnez    a1, .Lpex_err_a1
    mv      s2, a0                  /* fn scope_id */

    /* Parse parameter list */
    li      s3, 0                   /* param_count */
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_RPAREN
    beq     t0, t1, .Lpf_params_done
.Lpf_param_loop:
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_ID
    bne     t0, t1, .Lpex_syn
    mv      a0, s0
    lw      a1, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_VAL)(s0)
    lw      a2, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LEN)(s0)
    call    comp_intern_sym
    bnez    a1, .Lpex_err_a1
    mv      a1, a0
    mv      a0, s0
    call    _scope_add_var
    bnez    a1, .Lpex_err_a1
    addi    s3, s3, 1
    mv      a0, s0
    call    _p_advance              /* consume param id */
    bnez    a0, .Lpex_done
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_COMMA
    bne     t0, t1, .Lpf_params_done
    mv      a0, s0
    call    _p_advance              /* consume ',' */
    bnez    a0, .Lpex_done
    j       .Lpf_param_loop

.Lpf_params_done:
    mv      a0, s0
    li      a1, TOK_RPAREN
    call    _p_expect
    bnez    a0, .Lpex_done
    mv      a0, s0
    li      a1, TOK_LCURLY
    call    _p_expect
    bnez    a0, .Lpex_done

    /* Record FnMeta entry before body stmts */
    lw      t0, COMP_OFF_NUM_FNS(s0)
    li      t1, COMP_MAX_FNS
    bgeu    t0, t1, .Lpex_oom
    lw      t2, COMP_OFF_FNS(s0)
    slli    t3, t0, 3
    add     t2, t2, t3              /* &fns[t0] */
    lw      t4, COMP_OFF_CODE_LEN(s0)
    sw      t4, ITBC_FN_OFF_ENTRY_IP(t2)
    sh      s3, ITBC_FN_OFF_PARAM_COUNT(t2)
    addi    t3, t0, 1
    sw      t3, COMP_OFF_NUM_FNS(s0)
    /* Save fn_id in s3 (param_count is already stored in FnMeta!) */
    mv      s3, t0

    /* Parse function body statements (reset loop_depth across fun boundary) */
    lw      t0, COMP_OFF_LOOP_DEPTH(s0)
    sw      t0, 0(sp)
    sw      zero, COMP_OFF_LOOP_DEPTH(s0)
    mv      a0, s0
    li      a1, TOK_RCURLY
    call    _parse_stmts
    lw      t0, 0(sp)
    sw      t0, COMP_OFF_LOOP_DEPTH(s0)
    bnez    a0, .Lpex_done
    mv      a0, s0
    li      a1, TOK_RCURLY
    call    _p_expect
    bnez    a0, .Lpex_done

    /* Emit OP_RET_NULL at end of function body (implicit return null) */
    mv      a0, s0
    li      a1, OP_RET_NULL
    call    _emit_u8
    bnez    a0, .Lpex_done

    /* Store body var_count = total_scope_vars - param_count & pop scope */
    lw      t0, COMP_OFF_SCOPES(s0)
    li      t1, CSCOPE_SIZE
    mul     t1, s2, t1
    add     t0, t0, t1
    lhu     t2, CSCOPE_OFF_VAR_COUNT(t0)
    lhu     t3, CSCOPE_OFF_PARENT(t0)
    sw      t3, COMP_OFF_CUR_SCOPE(s0)

    lw      t4, COMP_OFF_FNS(s0)
    slli    t5, s3, 3
    add     t4, t4, t5
    lhu     t5, ITBC_FN_OFF_PARAM_COUNT(t4)
    sub     t2, t2, t5              /* body-only vars (may be 0 if dup param) */
    bgez    t2, .Lpf_vc_ok
    li      t2, 0
.Lpf_vc_ok:
    sh      t2, ITBC_FN_OFF_VAR_COUNT(t4)

    /* Patch jump over body & emit OP_MAKE_CLOSURE fn_id */
    mv      a0, s0
    mv      a1, s1
    call    _patch_jmp
    bnez    a0, .Lpex_done
    mv      a0, s0
    li      a1, OP_MAKE_CLOSURE
    call    _emit_u8
    bnez    a0, .Lpex_done
    mv      a0, s0
    mv      a1, s3
    call    _emit_u16
    bnez    a0, .Lpex_done

/* --- Postfix loop: { '(' [expr {',' expr}] ')' | '[' expr ']' | '.' id } --- */
.Lpex_calls:
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_LPAREN
    beq     t0, t1, .Lpex_call
    li      t1, TOK_LBRACK
    beq     t0, t1, .Lpex_index
    li      t1, TOK_DOT
    beq     t0, t1, .Lpex_dot
    j       .Lpex_ok

.Lpex_dot:
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LINE)(s0)
    sw      t0, COMP_OFF_EMIT_LINE(s0)
    lw      s1, COMP_OFF_LAST_EXPR_KIND(s0)
    lhu     s2, COMP_OFF_LAST_FIXUP_IDX(s0)
    mv      a0, s0
    call    _p_advance              /* consume '.' */
    bnez    a0, .Lpex_done
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_ID
    bne     t0, t1, .Lpex_syn

    /* Intern field sym_id & add field name to cstr pool */
    mv      a0, s0
    lw      a1, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_VAL)(s0)
    lw      a2, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LEN)(s0)
    call    comp_intern_sym
    bnez    a1, .Lpex_err_a1
    mv      s3, a0                  /* field_sym_id */

    mv      a0, s0
    lw      a1, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_VAL)(s0)
    lw      a2, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LEN)(s0)
    call    _add_cstr
    bnez    a1, .Lpex_err_a1
    sh      a0, COMP_OFF_LAST_FIELD_CSTR(s0)

    mv      a0, s0
    call    _p_advance              /* consume field id */
    bnez    a0, .Lpex_done

    mv      a0, s0
    li      a1, OP_GET_FIELD
    call    _emit_u8
    bnez    a0, .Lpex_done
    mv      a0, s0
    lhu     a1, COMP_OFF_LAST_FIELD_CSTR(s0)
    call    _emit_u16
    bnez    a0, .Lpex_done

    li      t0, EXPR_KIND_ID
    bne     s1, t0, .Lpex_dot_gen

    /* Base was unparenthesized bare id -> upgrade fixup to FIX_DOT_GET */
    lw      t1, COMP_OFF_FIXUPS(s0)
    li      t2, CFIX_SIZE
    mul     t2, s2, t2
    add     t1, t1, t2
    li      t3, FIX_DOT_GET
    sb      t3, CFIX_OFF_IS_ASSIGN(t1)
    sh      s3, CFIX_OFF_FIELD_SYM(t1)
    li      t0, EXPR_KIND_DOT_ID
    sw      t0, COMP_OFF_LAST_EXPR_KIND(s0)
    sh      s2, COMP_OFF_LAST_FIXUP_IDX(s0)
    j       .Lpex_calls

.Lpex_dot_gen:
    li      t0, EXPR_KIND_DOT
    sw      t0, COMP_OFF_LAST_EXPR_KIND(s0)
    j       .Lpex_calls

.Lpex_index:
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LINE)(s0)
    sw      t0, COMP_OFF_EMIT_LINE(s0)
    mv      a0, s0
    call    _p_advance              /* consume '[' */
    bnez    a0, .Lpex_done
    mv      a0, s0
    call    _parse_expr
    bnez    a0, .Lpex_done
    mv      a0, s0
    li      a1, TOK_RBRACK
    call    _p_expect
    bnez    a0, .Lpex_done
    mv      a0, s0
    li      a1, OP_INDEX_GET
    call    _emit_u8
    bnez    a0, .Lpex_done
    li      t0, EXPR_KIND_INDEX
    sw      t0, COMP_OFF_LAST_EXPR_KIND(s0)
    j       .Lpex_calls

.Lpex_call:
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LINE)(s0)
    sw      t0, COMP_OFF_EMIT_LINE(s0)
    mv      a0, s0
    call    _p_advance              /* consume '(' */
    bnez    a0, .Lpex_done

    li      s1, 0                   /* argc */
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_RPAREN
    beq     t0, t1, .Lpex_call_end

.Lpex_arg_loop:
    li      t1, 255
    bgeu    s1, t1, .Lpex_oom
    mv      a0, s0
    call    _parse_expr
    bnez    a0, .Lpex_done
    addi    s1, s1, 1
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_COMMA
    bne     t0, t1, .Lpex_call_end
    mv      a0, s0
    call    _p_advance              /* consume ',' */
    bnez    a0, .Lpex_done
    j       .Lpex_arg_loop

.Lpex_call_end:
    mv      a0, s0
    li      a1, TOK_RPAREN
    call    _p_expect
    bnez    a0, .Lpex_done
    mv      a0, s0
    li      a1, OP_CALL
    call    _emit_u8
    bnez    a0, .Lpex_done
    mv      a0, s0
    mv      a1, s1
    call    _emit_u8
    bnez    a0, .Lpex_done
    j       .Lpex_calls

.Lpex_ok:
    li      a0, ITTY_ERR_OK
    j       .Lpex_ret
.Lpex_syn:
    li      a0, ITTY_ERR_SYNTAX
    j       .Lpex_ret
.Lpex_err_lex:
    li      a0, ITTY_ERR_LEX
    j       .Lpex_ret
.Lpex_oom:
    li      a0, ITTY_ERR_RESOURCE
    j       .Lpex_ret
.Lpex_err_a1:
    mv      a0, a1
.Lpex_done:
.Lpex_ret:
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _parse_postfix, . - _parse_postfix


/* ----------------------------------------------------------------------------
 * comp_parse_module(a0 = comp, a1 = mod_idx, a2 = src_ptr, a3 = src_len)
 *   -> a0 = ITTY_ERR_OK | ERR_LEX | ERR_SYNTAX | ERR_RESOURCE
 * ---------------------------------------------------------------------------- */
.global comp_parse_module
.type   comp_parse_module, @function
comp_parse_module:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)

    mv      s0, a0                  /* comp */
    mv      s1, a1                  /* mod_idx */
    sw      s1, COMP_OFF_CUR_MOD(s0)
    sw      zero, COMP_OFF_HAS_PEEK(s0)
    sw      zero, COMP_OFF_PARSE_DEPTH(s0)
    sw      zero, COMP_OFF_LAST_LINE_NUM(s0)
    li      t0, 1
    sw      t0, COMP_OFF_EMIT_LINE(s0)

    /* Init lexer */
    addi    a0, s0, COMP_OFF_LEX_CTX
    mv      a1, a2
    mv      a2, a3
    lw      a3, COMP_OFF_STR_DECODE_BUF(s0)
    li      a4, COMP_STR_DECODE_CAP
    call    itty_lex_init

    /* Copy NUL-terminated module path into str_data for ITBC ModMeta.path_off */
    lw      t0, COMP_OFF_MODS(s0)
    li      t1, CMOD_SIZE
    mul     t1, s1, t1
    add     s3, t0, t1              /* s3 = &mods[mod_idx] */
    lw      a0, CMOD_OFF_PATH_PTR(s3)
    call    str_len
    addi    t2, a0, 1               /* path_len + NUL */
    lw      t3, COMP_OFF_STR_DATA_LEN(s0)
    lw      t4, COMP_OFF_STR_DATA_CAP(s0)
    sub     t5, t4, t3
    bltu    t5, t2, .Lpm_oom
    sw      t3, CMOD_OFF_PATH_STR_OFF(s3)
    lw      t4, COMP_OFF_STR_DATA(s0)
    add     t4, t4, t3              /* dst */
    lw      t5, CMOD_OFF_PATH_PTR(s3)
    add     t6, t5, t2
.Lpm_mpath_cpy:
    bgeu    t5, t6, .Lpm_mpath_done
    lbu     a0, 0(t5)
    sb      a0, 0(t4)
    addi    t5, t5, 1
    addi    t4, t4, 1
    j       .Lpm_mpath_cpy
.Lpm_mpath_done:
    add     t3, t3, t2
    sw      t3, COMP_OFF_STR_DATA_LEN(s0)

    /* Create module root scope (parent = COMP_NONE, in_fun = 0, has_env = 1 -> 2) */
    li      t0, COMP_NONE
    sw      t0, COMP_OFF_CUR_SCOPE(s0)
    mv      a0, s0
    li      a1, 2
    call    _scope_push
    bnez    a1, .Lpm_err_a1
    mv      s2, a0                  /* root_scope_id */

    /* Record root_scope_id and entry_ip on CompMod */
    lw      t0, COMP_OFF_MODS(s0)
    li      t1, CMOD_SIZE
    mul     t1, s1, t1
    add     t0, t0, t1              /* &mods[mod_idx] */
    sh      s2, CMOD_OFF_ROOT_SCOPE(t0)
    lw      t2, COMP_OFF_CODE_LEN(s0)
    sw      t2, CMOD_OFF_ENTRY_IP(t0)

    /* Prime first token */
    mv      a0, s0
    call    _p_advance
    bnez    a0, .Lpm_ret

    /* Parse leading `imp [id] str ';'` statements */
.Lpm_imp_loop:
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_KW_IMP
    bne     t0, t1, .Lpm_body

    mv      a0, s0
    call    _p_advance              /* consume 'imp' */
    bnez    a0, .Lpm_ret

    li      s3, COMP_NONE           /* prefix_sym = none */
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_ID
    bne     t0, t1, .Lpm_imp_path
    mv      a0, s0
    lw      a1, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_VAL)(s0)
    lw      a2, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LEN)(s0)
    call    comp_intern_sym
    bnez    a1, .Lpm_err_a1
    mv      s3, a0                  /* prefix_sym */
    mv      a0, s0
    call    _p_advance              /* consume prefix id */
    bnez    a0, .Lpm_ret

.Lpm_imp_path:
    lw      t0, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_KIND)(s0)
    li      t1, TOK_STR
    bne     t0, t1, .Lpm_syn

    /* Allocate CompImp and copy raw path bytes into scratch pool */
    lw      t2, COMP_OFF_NUM_IMPS(s0)
    li      t3, COMP_MAX_IMPS
    bgeu    t2, t3, .Lpm_oom

    lw      t4, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LEN)(s0)
    mv      a0, s0
    addi    a1, t4, 1
    call    comp_scratch_alloc
    beqz    a0, .Lpm_oom

    /* Copy raw path bytes + NUL */
    lw      t4, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LEN)(s0)
    lw      t5, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_VAL)(s0)
    mv      t6, a0
    add     a2, t5, t4
.Lpm_pcpy:
    bgeu    t5, a2, .Lpm_pcpy_done
    lbu     a3, 0(t5)
    sb      a3, 0(t6)
    addi    t5, t5, 1
    addi    t6, t6, 1
    j       .Lpm_pcpy
.Lpm_pcpy_done:
    sb      zero, 0(t6)

    /* Fill CompImp[num_imps] and append to mods[mod_idx].imp_head/tail */
    lw      t2, COMP_OFF_NUM_IMPS(s0)
    lw      t3, COMP_OFF_IMPS(s0)
    slli    t5, t2, 4               /* * CIMP_SIZE (16) */
    add     t3, t3, t5
    li      t5, COMP_NONE
    sh      t5, CIMP_OFF_NEXT(t3)
    sh      s3, CIMP_OFF_PREFIX_SYM(t3)
    sh      zero, CIMP_OFF_TARGET_KIND(t3)
    sh      zero, CIMP_OFF_TARGET_ID(t3)
    sw      a0, CIMP_OFF_RAW_PATH_PTR(t3)
    sh      t4, CIMP_OFF_RAW_PATH_LEN(t3)
    lw      t6, (COMP_OFF_CUR_TOK + ITTY_TOK_OFF_LINE)(s0)
    sh      t6, CIMP_OFF_LINE(t3)

    lw      t0, COMP_OFF_MODS(s0)
    li      t1, CMOD_SIZE
    mul     t1, s1, t1
    add     t0, t0, t1
    lhu     t6, CMOD_OFF_IMP_HEAD(t0)
    beq     t6, t5, .Lpm_imp_first
    lhu     t6, CMOD_OFF_IMP_TAIL(t0)
    lw      t5, COMP_OFF_IMPS(s0)
    slli    t6, t6, 4
    add     t5, t5, t6
    sh      t2, CIMP_OFF_NEXT(t5)
    sh      t2, CMOD_OFF_IMP_TAIL(t0)
    j       .Lpm_imp_inc
.Lpm_imp_first:
    sh      t2, CMOD_OFF_IMP_HEAD(t0)
    sh      t2, CMOD_OFF_IMP_TAIL(t0)
.Lpm_imp_inc:
    addi    t2, t2, 1
    sw      t2, COMP_OFF_NUM_IMPS(s0)

    mv      a0, s0
    call    _p_advance              /* consume path str */
    bnez    a0, .Lpm_ret
    mv      a0, s0
    li      a1, TOK_SEMI
    call    _p_expect
    bnez    a0, .Lpm_ret
    j       .Lpm_imp_loop

    /* Parse top-level statements until EOF */
.Lpm_body:
    mv      a0, s0
    li      a1, TOK_EOF
    call    _parse_stmts
    bnez    a0, .Lpm_ret

    /* Save module-level var_count & emit OP_HALT_MOD */
    lw      t0, COMP_OFF_SCOPES(s0)
    li      t1, CSCOPE_SIZE
    mul     t1, s2, t1
    add     t0, t0, t1
    lhu     t2, CSCOPE_OFF_VAR_COUNT(t0)

    lw      t0, COMP_OFF_MODS(s0)
    li      t1, CMOD_SIZE
    mul     t1, s1, t1
    add     t0, t0, t1
    sh      t2, CMOD_OFF_VAR_COUNT(t0)

    mv      a0, s0
    li      a1, OP_HALT_MOD
    call    _emit_u8
    bnez    a0, .Lpm_ret

    /* Record module bytecode end offset for IP -> module lookup */
    lw      t0, COMP_OFF_MODS(s0)
    li      t1, CMOD_SIZE
    mul     t1, s1, t1
    add     t0, t0, t1
    lw      t2, COMP_OFF_CODE_LEN(s0)
    sw      t2, CMOD_OFF_CODE_END_IP(t0)
    li      a0, ITTY_ERR_OK
    j       .Lpm_ret

.Lpm_syn:
    li      a0, ITTY_ERR_SYNTAX
    j       .Lpm_ret
.Lpm_oom:
    li      a0, ITTY_ERR_RESOURCE
    j       .Lpm_ret
.Lpm_err_a1:
    mv      a0, a1
.Lpm_ret:
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size comp_parse_module, . - comp_parse_module
