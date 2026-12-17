/*
 * ============================================================================
 * Itty Runtime — `sys` & `val` Standard Library Builtins (`itty_stdlib.S`)
 * ============================================================================
 * Dispatcher:
 *   itty_call_builtin(a0 = vm, a1 = bi_id, a2 = args_ptr, a3 = argc)
 *     -> (a0 = result_val, a1 = ITTY_ERR_OK | ERR_CALL | ERR_TYPE | ERR_DOMAIN | ERR_RESOURCE)
 *
 * Note: `args_ptr[0..argc-1]` lives on the GC-rooted `vstack`, so any builtin
 * that allocates on the GC heap simply reloads arguments from `args_ptr` after
 * allocation.
 *
 * Reference: README.md §Standard Library, oasis32/README.md §6.2–§6.3
 * ============================================================================
 */

#include "itty_vm.h"

.section .text.itty_call_builtin, "ax", @progbits

/* ----------------------------------------------------------------------------
 * Internal helpers
 * ---------------------------------------------------------------------------- */

/* _is_obj_type(a0 = val, a1 = hdr_type_byte) -> a0 = 1 if match else 0 */
.type   _is_obj_type, @function
_is_obj_type:
    andi    t0, a0, ITTY_TAG_MASK
    li      t1, ITTY_TAG_OBJ
    bne     t0, t1, .Liot_no
    lw      t0, ITTY_OBJ_OFF_HDR(a0)
    andi    t0, t0, ITTY_HDR_TYPE_MASK
    bne     t0, a1, .Liot_no
    li      a0, 1
    ret
.Liot_no:
    li      a0, 0
    ret
.size _is_obj_type, . - _is_obj_type

/* _eq_vals(a0 = a, a1 = b) -> a0 = 1 or 0 (raw bool) */
.type   _eq_vals, @function
_eq_vals:
    /* Fixnum? */
    andi    t0, a0, 1
    bnez    t0, .Leq_not_int
    beq     a0, a1, .Leq_yes
    j       .Leq_no
.Leq_not_int:
    /* Boolean immediate? */
    addi    t0, a0, -ITTY_VAL_FALSE
    andi    t0, t0, -9
    bnez    t0, .Leq_not_bool
    beq     a0, a1, .Leq_yes
    j       .Leq_no
.Leq_not_bool:
    /* Null immediate? */
    li      t0, ITTY_VAL_NULL
    bne     a0, t0, .Leq_not_null
    beq     a0, a1, .Leq_yes
    j       .Leq_no
.Leq_not_null:
    /* Both heap objects? */
    andi    t0, a0, ITTY_TAG_MASK
    li      t1, ITTY_TAG_OBJ
    bne     t0, t1, .Leq_no
    andi    t0, a1, ITTY_TAG_MASK
    bne     t0, t1, .Leq_no

    lw      t0, ITTY_OBJ_OFF_HDR(a0)
    lw      t1, ITTY_OBJ_OFF_HDR(a1)
    andi    t0, t0, ITTY_HDR_TYPE_MASK
    andi    t1, t1, ITTY_HDR_TYPE_MASK
    bne     t0, t1, .Leq_no

    li      t2, ITTY_HDR_VEC
    beq     t0, t2, .Leq_ref
    li      t2, ITTY_HDR_MAP
    beq     t0, t2, .Leq_ref
    li      t2, ITTY_HDR_STR
    bne     t0, t2, .Leq_no         /* Closure never compares equal */

    /* String byte-for-byte comparison */
    lw      t0, ITTY_STR_OFF_LEN(a0)
    lw      t1, ITTY_STR_OFF_LEN(a1)
    bne     t0, t1, .Leq_no
    beqz    t0, .Leq_yes
    srli    t0, t0, 1               /* byte len */
    lw      t1, ITTY_STR_OFF_BUF(a0)
    lw      t2, ITTY_STR_OFF_BUF(a1)
    addi    t1, t1, ITTY_RAWBUF_OFF_DATA
    addi    t2, t2, ITTY_RAWBUF_OFF_DATA
    add     t3, t1, t0
.Leq_scmp:
    bgeu    t1, t3, .Leq_yes
    lbu     t4, 0(t1)
    lbu     t5, 0(t2)
    bne     t4, t5, .Leq_no
    addi    t1, t1, 1
    addi    t2, t2, 1
    j       .Leq_scmp

.Leq_ref:
    beq     a0, a1, .Leq_yes
.Leq_no:
    li      a0, 0
    ret
.Leq_yes:
    li      a0, 1
    ret
.size _eq_vals, . - _eq_vals

/* _fmt_int(a0 = tagged_fixnum, a1 = dst_16b) -> a0 = len */
.type   _fmt_int, @function
_fmt_int:
    srai    t0, a0, 1               /* raw 31-bit signed */
    mv      t1, a1                  /* dst */
    bnez    t0, .Lfi_nz
    li      t2, '0'
    sb      t2, 0(t1)
    li      a0, 1
    ret
.Lfi_nz:
    bgez    t0, .Lfi_pos
    li      t2, '-'
    sb      t2, 0(t1)
    addi    t1, t1, 1
    neg     t0, t0                  /* unsigned magnitude */
.Lfi_pos:
    mv      t2, t1                  /* digit start */
    li      t3, 10
.Lfi_div:
    remu    t4, t0, t3
    divu    t0, t0, t3
    addi    t4, t4, '0'
    sb      t4, 0(t1)
    addi    t1, t1, 1
    bnez    t0, .Lfi_div

    /* Reverse digits in [t2, t1 - 1] */
    addi    t3, t1, -1
.Lfi_rev:
    bgeu    t2, t3, .Lfi_done
    lbu     t4, 0(t2)
    lbu     t5, 0(t3)
    sb      t5, 0(t2)
    sb      t4, 0(t3)
    addi    t2, t2, 1
    addi    t3, t3, -1
    j       .Lfi_rev
.Lfi_done:
    sub     a0, t1, a1
    ret
.size _fmt_int, . - _fmt_int

/* _fmt_val_slice(a0 = val, a1 = tmp_16b) -> (a0 = bytes_ptr, a1 = len) */
.global itty_fmt_val_slice
.type   itty_fmt_val_slice, @function
.type   _fmt_val_slice, @function
itty_fmt_val_slice:
_fmt_val_slice:
    andi    t0, a0, 1
    bnez    t0, .Lfvs_obj
    /* Integer */
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    mv      s0, a1
    call    _fmt_int
    mv      a1, a0
    mv      a0, s0
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Lfvs_obj:
    andi    t0, a0, ITTY_TAG_MASK
    li      t1, ITTY_TAG_OBJ
    bne     t0, t1, .Lfvs_imm
    lw      t0, ITTY_OBJ_OFF_HDR(a0)
    andi    t0, t0, ITTY_HDR_TYPE_MASK
    li      t1, ITTY_HDR_STR
    beq     t0, t1, .Lfvs_str
    li      t1, ITTY_HDR_VEC
    beq     t0, t1, .Lfvs_vec
    li      t1, ITTY_HDR_MAP
    beq     t0, t1, .Lfvs_map
    j       .Lfvs_fun
.Lfvs_imm:
    li      t1, ITTY_VAL_TRUE
    beq     a0, t1, .Lfvs_true
    li      t1, ITTY_VAL_FALSE
    beq     a0, t1, .Lfvs_false
    li      t1, ITTY_VAL_NULL
    beq     a0, t1, .Lfvs_null
.Lfvs_fun:
    la      a0, _str_fun_lit
    li      a1, 5
    ret
.Lfvs_true:
    la      a0, _str_true_lit
    li      a1, 4
    ret
.Lfvs_false:
    la      a0, _str_false_lit
    li      a1, 5
    ret
.Lfvs_null:
    la      a0, _str_null_lit
    li      a1, 4
    ret
.Lfvs_vec:
    la      a0, _str_vec_lit
    li      a1, 5
    ret
.Lfvs_map:
    la      a0, _str_map_lit
    li      a1, 5
    ret
.Lfvs_str:
    lw      a1, ITTY_STR_OFF_LEN(a0)
    srli    a1, a1, 1
    beqz    a1, .Lfvs_empty
    lw      a0, ITTY_STR_OFF_BUF(a0)
    addi    a0, a0, ITTY_RAWBUF_OFF_DATA
    ret
.Lfvs_empty:
    la      a0, _str_fun_lit
    li      a1, 0
    ret
.size _fmt_val_slice, . - _fmt_val_slice


/* ----------------------------------------------------------------------------
 * Public: itty_call_builtin(a0 = vm, a1 = bi_id, a2 = args_ptr, a3 = argc)
 *   -> (a0 = result_val, a1 = err)
 * ---------------------------------------------------------------------------- */
.global itty_call_builtin
.type   itty_call_builtin, @function
itty_call_builtin:
    li      t0, ITTY_BI_COUNT
    bgeu    a1, t0, .Lbi_ext

    addi    sp, sp, -48             /* 16B tmp at 0(sp), saved regs at 16..47 */
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)
    sw      s3, 28(sp)
    sw      s4, 24(sp)

    mv      s0, a0                  /* vm */
    mv      s1, a2                  /* args_ptr */
    mv      s2, a3                  /* argc */

    la      t0, _bi_jtab
    slli    t1, a1, 2
    add     t0, t0, t1
    lw      t0, 0(t0)
    jr      t0

.Lbi_ext:
    /* 2D extension builtin: bi_id >= 256 -> (mod_id = bi_id>>8, fn_idx = bi_id&0xFF) */
    srli    t0, a1, ITTY_EXT_MOD_SHIFT
    beqz    t0, .Lbi_ext_host
    lw      t1, VM_OFF_MOD_TABLE(a0)
    beqz    t1, .Lbi_ext_host
    lw      t2, VM_MODTBL_OFF_MAX_ID(t1)
    bgtu    t0, t2, .Lbi_ext_err
    slli    t2, t0, 3
    add     t1, t1, t2
    lw      t1, (VM_MODTBL_OFF_ENTRIES + VM_MODTBL_ENTRY_OFF_BASE)(t1)
    beqz    t1, .Lbi_ext_err
    andi    t2, a1, ITTY_EXT_FN_MASK
    lhu     t3, IMOD_HDR_OFF_FN_COUNT(t1)
    bgeu    t2, t3, .Lbi_ext_err
    slli    t2, t2, 2
    add     t2, t1, t2
    lw      t2, IMOD_HDR_OFF_FN_OFFS(t2)
    add     t2, t1, t2              /* target = mod_base + fn_offs[fn_idx] */
    jr      t2

.Lbi_ext_host:
    lw      t0, VM_OFF_HOST_OPS(a0)
    beqz    t0, .Lbi_ext_err
    lw      t0, ITTY_HOST_OFF_CALL_EXT(t0)
    beqz    t0, .Lbi_ext_err
    jr      t0
.Lbi_ext_err:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret

/* === sys module === */

/* argv() */
.Lbi_argv:
    bnez    s2, .Lbi_err_call
    lw      a0, VM_OFF_ARGV_VEC(s0)
    j       .Lbi_ok

/* exit(code) */
.Lbi_exit:
    li      t0, 1
    bne     s2, t0, .Lbi_err_call
    lw      t0, 0(s1)
    andi    t1, t0, 1
    bnez    t1, .Lbi_err_type
    srai    a1, t0, 1               /* raw exit code */
    mv      a0, s0
    j       itty_vm_unwind

/* fail(...) */
.Lbi_fail:
    mv      a0, s1                  /* args_ptr (args_end is vstack_ptr s2 in VM) */
    li      a1, ITTY_ERR_FAIL
    j       .Lbi_ret

/* print(...) */
.Lbi_print:
    beqz    s2, .Lbi_err_call
    lw      t0, VM_OFF_HOST_OPS(s0)
    lw      s3, ITTY_HOST_OFF_WRITE_STDOUT(t0)
    beqz    s3, .Lbi_ret_zero
    li      s4, 0                   /* i = 0 */
.Lpr_loop:
    bgeu    s4, s2, .Lbi_ret_zero
    slli    t0, s4, 2
    add     t0, s1, t0
    lw      a0, 0(t0)
    mv      a1, sp                  /* 16B tmp buf */
    call    _fmt_val_slice          /* a0 = ptr, a1 = len */
    beqz    a1, .Lpr_next
    mv      a2, a1                  /* len */
    mv      a1, a0                  /* ptr */
    lw      a0, VM_OFF_HOST_CTX(s0)
    jalr    ra, s3, 0
.Lpr_next:
    addi    s4, s4, 1
    j       .Lpr_loop

/* === val: identity & type predicates === */

.Lbi_eq:
    li      t0, 2
    bne     s2, t0, .Lbi_err_call
    lw      a0, 0(s1)
    lw      a1, 4(s1)
    call    _eq_vals
    j       .Lbi_ret_bool

.Lbi_ne:
    li      t0, 2
    bne     s2, t0, .Lbi_err_call
    lw      a0, 0(s1)
    lw      a1, 4(s1)
    call    _eq_vals
    xori    a0, a0, 1
    j       .Lbi_ret_bool

.Lbi_isnull:
    li      t0, 1
    bne     s2, t0, .Lbi_err_call
    lw      t0, 0(s1)
    addi    t0, t0, -ITTY_VAL_NULL
    seqz    a0, t0
    j       .Lbi_ret_bool

.Lbi_isbool:
    li      t0, 1
    bne     s2, t0, .Lbi_err_call
    lw      t0, 0(s1)
    addi    t0, t0, -ITTY_VAL_FALSE
    andi    t0, t0, -9
    seqz    a0, t0
    j       .Lbi_ret_bool

.Lbi_isint:
    li      t0, 1
    bne     s2, t0, .Lbi_err_call
    lw      t0, 0(s1)
    andi    t0, t0, 1
    seqz    a0, t0
    j       .Lbi_ret_bool

.Lbi_isstr:
    li      t0, 1
    bne     s2, t0, .Lbi_err_call
    lw      a0, 0(s1)
    li      a1, ITTY_HDR_STR
    call    _is_obj_type
    j       .Lbi_ret_bool

.Lbi_isvec:
    li      t0, 1
    bne     s2, t0, .Lbi_err_call
    lw      a0, 0(s1)
    li      a1, ITTY_HDR_VEC
    call    _is_obj_type
    j       .Lbi_ret_bool

.Lbi_isfun:
    li      t0, 1
    bne     s2, t0, .Lbi_err_call
    lw      a0, 0(s1)
    andi    t0, a0, ITTY_IMM_TAG_MASK
    li      t1, ITTY_VAL_BUILTIN_TAG
    beq     t0, t1, .Lbi_ret_true
    li      a1, ITTY_HDR_CLOSURE
    call    _is_obj_type
    j       .Lbi_ret_bool

/* === opfuncs: boolean logic (eager, all args bool) === */

.Lbi_and:
    li      t0, 2
    bltu    s2, t0, .Lbi_err_call
    li      a0, ITTY_VAL_TRUE
    li      t1, 0
.Land_loop:
    bgeu    t1, s2, .Lbi_ok
    slli    t2, t1, 2
    add     t2, s1, t2
    lw      t3, 0(t2)
    addi    t4, t3, -ITTY_VAL_FALSE
    andi    t5, t4, -9
    bnez    t5, .Lbi_err_type
    bnez    t4, .Land_next
    li      a0, ITTY_VAL_FALSE
.Land_next:
    addi    t1, t1, 1
    j       .Land_loop

.Lbi_or:
    li      t0, 2
    bltu    s2, t0, .Lbi_err_call
    li      a0, ITTY_VAL_FALSE
    li      t1, 0
.Lor_loop:
    bgeu    t1, s2, .Lbi_ok
    slli    t2, t1, 2
    add     t2, s1, t2
    lw      t3, 0(t2)
    addi    t4, t3, -ITTY_VAL_FALSE
    andi    t5, t4, -9
    bnez    t5, .Lbi_err_type
    beqz    t4, .Lor_next
    li      a0, ITTY_VAL_TRUE
.Lor_next:
    addi    t1, t1, 1
    j       .Lor_loop

.Lbi_not:
    li      t0, 1
    bne     s2, t0, .Lbi_err_call
    lw      t0, 0(s1)
    addi    t1, t0, -ITTY_VAL_FALSE
    andi    t1, t1, -9
    bnez    t1, .Lbi_err_type
    xori    a0, t0, (ITTY_VAL_FALSE ^ ITTY_VAL_TRUE)
    j       .Lbi_ok

/* === val: integer arithmetic === */

.Lbi_add:
    la      s3, itty_arith_add
    j       .Lbi_fold_arith
.Lbi_sub:
    la      s3, itty_arith_sub
    j       .Lbi_fold_arith
.Lbi_mul:
    la      s3, itty_arith_mul
.Lbi_fold_arith:
    li      t0, 2
    bltu    s2, t0, .Lbi_err_call
    lw      a0, 0(s1)
    andi    t0, a0, 1
    bnez    t0, .Lbi_err_type
    li      s4, 1
.Lfa_loop:
    bgeu    s4, s2, .Lbi_ok
    slli    t0, s4, 2
    add     t0, s1, t0
    lw      a1, 0(t0)
    andi    t1, a1, 1
    bnez    t1, .Lbi_err_type
    jalr    ra, s3, 0
    bnez    a1, .Lbi_err_a1
    addi    s4, s4, 1
    j       .Lfa_loop

.Lbi_div:
    la      s3, itty_arith_div
    j       .Lbi_bin_arith
.Lbi_mod:
    la      s3, itty_arith_mod
    j       .Lbi_bin_arith
.Lbi_shl:
    la      s3, itty_arith_shl
    j       .Lbi_bin_arith
.Lbi_shr_s:
    la      s3, itty_arith_shr_s
    j       .Lbi_bin_arith
.Lbi_shr_u:
    la      s3, itty_arith_shr_u
.Lbi_bin_arith:
    li      t0, 2
    bne     s2, t0, .Lbi_err_call
    lw      a0, 0(s1)
    lw      a1, 4(s1)
    or      t0, a0, a1
    andi    t0, t0, 1
    bnez    t0, .Lbi_err_type
    jalr    ra, s3, 0
    j       .Lbi_ret

.Lbi_neg:
    li      t0, 1
    bne     s2, t0, .Lbi_err_call
    lw      a0, 0(s1)
    andi    t0, a0, 1
    bnez    t0, .Lbi_err_type
    call    itty_arith_neg
    j       .Lbi_ret

.Lbi_muldiv:
    li      t0, 3
    bne     s2, t0, .Lbi_err_call
    lw      a0, 0(s1)
    lw      a1, 4(s1)
    lw      a2, 8(s1)
    or      t0, a0, a1
    or      t0, t0, a2
    andi    t0, t0, 1
    bnez    t0, .Lbi_err_type
    call    itty_arith_muldiv
    j       .Lbi_ret

/* === val: integer comparisons === */

.Lbi_lt:
    li      t0, 2; bne s2, t0, .Lbi_err_call
    lw      t0, 0(s1); lw t1, 4(s1); or t2, t0, t1; andi t2, t2, 1; bnez t2, .Lbi_err_type
    slt     a0, t0, t1
    j       .Lbi_ret_bool

.Lbi_le:
    li      t0, 2; bne s2, t0, .Lbi_err_call
    lw      t0, 0(s1); lw t1, 4(s1); or t2, t0, t1; andi t2, t2, 1; bnez t2, .Lbi_err_type
    slt     a0, t1, t0
    xori    a0, a0, 1
    j       .Lbi_ret_bool

.Lbi_gt:
    li      t0, 2; bne s2, t0, .Lbi_err_call
    lw      t0, 0(s1); lw t1, 4(s1); or t2, t0, t1; andi t2, t2, 1; bnez t2, .Lbi_err_type
    slt     a0, t1, t0
    j       .Lbi_ret_bool

.Lbi_ge:
    li      t0, 2; bne s2, t0, .Lbi_err_call
    lw      t0, 0(s1); lw t1, 4(s1); or t2, t0, t1; andi t2, t2, 1; bnez t2, .Lbi_err_type
    slt     a0, t0, t1
    xori    a0, a0, 1
    j       .Lbi_ret_bool

/* === val: bitwise === */

.Lbi_band:
    li      t0, 2; bltu s2, t0, .Lbi_err_call
    lw      a0, 0(s1); andi t0, a0, 1; bnez t0, .Lbi_err_type
    li      t1, 1
.Lba_loop:
    bgeu    t1, s2, .Lbi_ok
    slli    t2, t1, 2; add t2, s1, t2; lw t3, 0(t2)
    andi    t4, t3, 1; bnez t4, .Lbi_err_type
    and     a0, a0, t3
    addi    t1, t1, 1
    j       .Lba_loop

.Lbi_bor:
    li      t0, 2; bltu s2, t0, .Lbi_err_call
    lw      a0, 0(s1); andi t0, a0, 1; bnez t0, .Lbi_err_type
    li      t1, 1
.Lbo_loop:
    bgeu    t1, s2, .Lbi_ok
    slli    t2, t1, 2; add t2, s1, t2; lw t3, 0(t2)
    andi    t4, t3, 1; bnez t4, .Lbi_err_type
    or      a0, a0, t3
    addi    t1, t1, 1
    j       .Lbo_loop

.Lbi_bxor:
    li      t0, 2; bltu s2, t0, .Lbi_err_call
    lw      a0, 0(s1); andi t0, a0, 1; bnez t0, .Lbi_err_type
    li      t1, 1
.Lbx_loop:
    bgeu    t1, s2, .Lbi_ok
    slli    t2, t1, 2; add t2, s1, t2; lw t3, 0(t2)
    andi    t4, t3, 1; bnez t4, .Lbi_err_type
    xor     a0, a0, t3
    addi    t1, t1, 1
    j       .Lbx_loop

.Lbi_bnot:
    li      t0, 1; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); andi t0, a0, 1; bnez t0, .Lbi_err_type
    xori    a0, a0, -2
    j       .Lbi_ok

/* === val: strings === */

.Lbi_str:
    li      t0, 2; bne s2, t0, .Lbi_err_call
    lw      t0, 0(s1); lw t1, 4(s1); or t2, t0, t1; andi t2, t2, 1; bnez t2, .Lbi_err_type
    mv      a0, s0
    srai    a1, t0, 1
    srai    a2, t1, 1
    call    itty_str_new
    j       .Lbi_ret

.Lbi_slen:
    li      t0, 1; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_STR; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      t0, 0(s1)
    lw      a0, ITTY_STR_OFF_LEN(t0)
    j       .Lbi_ok

.Lbi_sget:
    li      t0, 2; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_STR; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      t0, 4(s1); andi t1, t0, 1; bnez t1, .Lbi_err_type
    srai    t0, t0, 1               /* idx */
    lw      t1, 0(s1)
    lw      t2, ITTY_STR_OFF_LEN(t1)
    srli    t2, t2, 1               /* len */
    bgeu    t0, t2, .Lbi_err_domain
    lw      t3, ITTY_STR_OFF_BUF(t1)
    addi    t3, t3, ITTY_RAWBUF_OFF_DATA
    add     t3, t3, t0
    lbu     a0, 0(t3)
    slli    a0, a0, 1
    j       .Lbi_ok

.Lbi_sset:
    li      t0, 3; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_STR; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      t0, 4(s1); lw t4, 8(s1); or t1, t0, t4; andi t1, t1, 1; bnez t1, .Lbi_err_type
    srai    t0, t0, 1               /* idx */
    lw      t1, 0(s1)
    lw      t2, ITTY_STR_OFF_LEN(t1)
    srli    t2, t2, 1
    bgeu    t0, t2, .Lbi_err_domain
    lw      t3, ITTY_STR_OFF_BUF(t1)
    addi    t3, t3, ITTY_RAWBUF_OFF_DATA
    add     t3, t3, t0
    srai    t4, t4, 1
    sb      t4, 0(t3)
    j       .Lbi_ret_zero

.Lbi_spush:
    li      t0, 2; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_STR; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      t0, 4(s1); andi t1, t0, 1; bnez t1, .Lbi_err_type
    mv      a0, s0
    lw      a1, 0(s1)
    srai    a2, t0, 1
    call    itty_str_push
    bnez    a1, .Lbi_err_a1
    j       .Lbi_ret_zero

.Lbi_spop:
    li      t0, 1; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_STR; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      a0, 0(s1)
    call    itty_str_pop
    j       .Lbi_ret

.Lbi_sreserve:
    li      t0, 2; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_STR; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      t0, 4(s1); andi t1, t0, 1; bnez t1, .Lbi_err_type
    mv      a0, s0
    lw      a1, 0(s1)
    srai    a2, t0, 1
    call    itty_str_reserve
    bnez    a1, .Lbi_err_a1
    j       .Lbi_ret_zero

.Lbi_sclear:
    li      t0, 1; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_STR; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      t0, 0(s1)
    sw      zero, ITTY_STR_OFF_LEN(t0)
    j       .Lbi_ret_zero

.Lbi_vreserve:
    li      t0, 2; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_VEC; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      t0, 4(s1); andi t1, t0, 1; bnez t1, .Lbi_err_type
    mv      a0, s0
    lw      a1, 0(s1)
    srai    a2, t0, 1
    call    itty_vec_reserve
    bnez    a1, .Lbi_err_a1
    j       .Lbi_ret_zero

.Lbi_vclear:
    li      t0, 1; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_VEC; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      a0, 0(s1)
    call    itty_vec_clear
    j       .Lbi_ret_zero

.Lbi_scat:
    beqz    s2, .Lbi_err_call
    /* Pass 1: validate all args are Str & sum lengths */
    li      s3, 0                   /* total_len */
    li      s4, 0
.Lsc_chk:
    bgeu    s4, s2, .Lsc_alloc
    slli    t0, s4, 2; add t0, s1, t0; lw a0, 0(t0)
    li      a1, ITTY_HDR_STR; call _is_obj_type; beqz a0, .Lbi_err_type
    slli    t0, s4, 2; add t0, s1, t0; lw t1, 0(t0)
    lw      t2, ITTY_STR_OFF_LEN(t1)
    srli    t2, t2, 1
    add     s3, s3, t2
    addi    s4, s4, 1
    j       .Lsc_chk

.Lsc_alloc:
    mv      a0, s0
    mv      a1, s3
    li      a2, 0
    call    itty_str_new
    bnez    a1, .Lbi_err_a1
    beqz    s3, .Lbi_ok

    /* Pass 2: reload args from rooted vstack & copy bytes */
    lw      t0, ITTY_STR_OFF_BUF(a0)
    addi    t0, t0, ITTY_RAWBUF_OFF_DATA /* dst */
    li      s4, 0
.Lsc_cpy_arg:
    bgeu    s4, s2, .Lbi_ok
    slli    t1, s4, 2; add t1, s1, t1; lw t2, 0(t1)
    lw      t3, ITTY_STR_OFF_LEN(t2)
    srli    t3, t3, 1
    beqz    t3, .Lsc_next
    lw      t4, ITTY_STR_OFF_BUF(t2)
    addi    t4, t4, ITTY_RAWBUF_OFF_DATA
    add     t5, t4, t3
.Lsc_cpy_b:
    lbu     t6, 0(t4)
    sb      t6, 0(t0)
    addi    t4, t4, 1
    addi    t0, t0, 1
    bltu    t4, t5, .Lsc_cpy_b
.Lsc_next:
    addi    s4, s4, 1
    j       .Lsc_cpy_arg

.Lbi_fmt:
    beqz    s2, .Lbi_err_call
    mv      a0, s0
    li      a1, 0
    li      a2, 0
    call    itty_str_new
    bnez    a1, .Lbi_err_a1
    /* Root accumulator Str in gc_ctx.scratch2 (untouched by itty_str_push!) */
    sw      a0, ITTY_GC_OFF_SCRATCH2(s0)

    li      s4, 0
.Lfmt_arg:
    bgeu    s4, s2, .Lfmt_done
    /* Push bytes of arg[s4] one by one; reload arg[s4] if it's a Str since push may GC! */
    slli    t0, s4, 2; add t0, s1, t0; lw a0, 0(t0)
    mv      a1, sp
    call    _fmt_val_slice          /* a0 = ptr, a1 = len */
    beqz    a1, .Lfmt_next_arg

    /* Check if arg[s4] is a Str (heap pointer that can move during push!) */
    slli    t0, s4, 2; add t0, s1, t0; lw t1, 0(t0)
    andi    t2, t1, ITTY_TAG_MASK
    li      t3, ITTY_TAG_OBJ
    bne     t2, t3, .Lfmt_static
    lw      t2, ITTY_OBJ_OFF_HDR(t1)
    andi    t2, t2, ITTY_HDR_TYPE_MASK
    li      t3, ITTY_HDR_STR
    bne     t2, t3, .Lfmt_static

    /* Arg is a Str: index by offset s3 and reload from vstack each byte */
    li      s3, 0
.Lfmt_str_b:
    slli    t0, s4, 2; add t0, s1, t0; lw t1, 0(t0)
    lw      t2, ITTY_STR_OFF_LEN(t1)
    srli    t2, t2, 1
    bgeu    s3, t2, .Lfmt_next_arg
    lw      t3, ITTY_STR_OFF_BUF(t1)
    addi    t3, t3, ITTY_RAWBUF_OFF_DATA
    add     t3, t3, s3
    lbu     a2, 0(t3)
    mv      a0, s0
    lw      a1, ITTY_GC_OFF_SCRATCH2(s0)
    call    itty_str_push
    bnez    a1, .Lfmt_oom
    sw      a0, ITTY_GC_OFF_SCRATCH2(s0)
    addi    s3, s3, 1
    j       .Lfmt_str_b

.Lfmt_static:
    /* Non-moving buffer (sp tmp or .rodata) */
    mv      s3, a0                  /* cur ptr */
    /* Save end ptr in scratch3 (safe: non-heap raw ptr? NO! scratch3 is GC-scanned!)
       Use stack slot 16(sp) instead! */
    add     t0, a0, a1
    sw      t0, 16(sp)              /* end ptr */
.Lfmt_st_b:
    lw      t0, 16(sp)
    bgeu    s3, t0, .Lfmt_next_arg
    lbu     a2, 0(s3)
    mv      a0, s0
    lw      a1, ITTY_GC_OFF_SCRATCH2(s0)
    call    itty_str_push
    bnez    a1, .Lfmt_oom
    sw      a0, ITTY_GC_OFF_SCRATCH2(s0)
    addi    s3, s3, 1
    j       .Lfmt_st_b

.Lfmt_next_arg:
    addi    s4, s4, 1
    j       .Lfmt_arg

.Lfmt_done:
    lw      a0, ITTY_GC_OFF_SCRATCH2(s0)
    sw      zero, ITTY_GC_OFF_SCRATCH2(s0)
    j       .Lbi_ok
.Lfmt_oom:
    sw      zero, ITTY_GC_OFF_SCRATCH2(s0)
    j       .Lbi_err_a1

/* === val: vectors === */

.Lbi_vec:
    mv      a0, s0
    mv      a1, s2                  /* init_cap = argc */
    call    itty_vec_new
    bnez    a1, .Lbi_err_a1
    beqz    s2, .Lbi_ok
    lw      t0, ITTY_VEC_OFF_BUF(a0)
    addi    t0, t0, ITTY_VALBUF_OFF_DATA
    mv      t1, s1                  /* args_ptr (freshly updated by GC!) */
    slli    t2, s2, 2
    add     t3, t1, t2
.Lvec_cpy:
    lw      t4, 0(t1)
    sw      t4, 0(t0)
    addi    t1, t1, 4
    addi    t0, t0, 4
    bltu    t1, t3, .Lvec_cpy
    slli    t0, s2, 1
    sw      t0, ITTY_VEC_OFF_LEN(a0)
    j       .Lbi_ok

.Lbi_vlen:
    li      t0, 1; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_VEC; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      t0, 0(s1)
    lw      a0, ITTY_VEC_OFF_LEN(t0)
    j       .Lbi_ok

.Lbi_vget:
    li      t0, 2; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_VEC; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      t0, 4(s1); andi t1, t0, 1; bnez t1, .Lbi_err_type
    srai    t0, t0, 1
    lw      t1, 0(s1)
    lw      t2, ITTY_VEC_OFF_LEN(t1)
    srli    t2, t2, 1
    bgeu    t0, t2, .Lbi_err_domain
    lw      t3, ITTY_VEC_OFF_BUF(t1)
    addi    t3, t3, ITTY_VALBUF_OFF_DATA
    slli    t0, t0, 2
    add     t3, t3, t0
    lw      a0, 0(t3)
    j       .Lbi_ok

.Lbi_vset:
    li      t0, 3; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_VEC; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      t0, 4(s1); andi t1, t0, 1; bnez t1, .Lbi_err_type
    srai    t0, t0, 1
    lw      t1, 0(s1)
    lw      t2, ITTY_VEC_OFF_LEN(t1)
    srli    t2, t2, 1
    bgeu    t0, t2, .Lbi_err_domain
    lw      t3, ITTY_VEC_OFF_BUF(t1)
    addi    t3, t3, ITTY_VALBUF_OFF_DATA
    slli    t0, t0, 2
    add     t3, t3, t0
    lw      t4, 8(s1)
    sw      t4, 0(t3)
    j       .Lbi_ret_zero

.Lbi_vpush:
    li      t0, 2; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_VEC; call _is_obj_type; beqz a0, .Lbi_err_type
    mv      a0, s0
    lw      a1, 0(s1)
    lw      a2, 4(s1)
    call    itty_vec_push
    bnez    a1, .Lbi_err_a1
    j       .Lbi_ret_zero

.Lbi_vpop:
    li      t0, 1; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_VEC; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      a0, 0(s1)
    call    itty_vec_pop
    j       .Lbi_ret

.Lbi_ismap:
    li      t0, 1; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_MAP; call _is_obj_type
    j       .Lbi_ret_bool

.Lbi_map:
    andi    t0, s2, 1
    bnez    t0, .Lbi_err_call       /* odd arg count */
    mv      a0, s0
    call    itty_map_new
    bnez    a1, .Lbi_err_a1
    mv      s3, a0                  /* s3 = map (refreshed by each itty_map_set) */
    li      s4, 0                   /* s4 = arg index */
.Lbm_loop:
    bgeu    s4, s2, .Lbm_done
    slli    t0, s4, 2
    add     t0, s1, t0
    mv      a0, s0
    mv      a1, s3
    lw      a2, 0(t0)               /* key */
    lw      a3, 4(t0)               /* val */
    call    itty_map_set
    bnez    a1, .Lbi_err_a1
    mv      s3, a0
    addi    s4, s4, 2
    j       .Lbm_loop
.Lbm_done:
    mv      a0, s3
    j       .Lbi_ok

.Lbi_mlen:
    li      t0, 1; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_MAP; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      t0, 0(s1)
    lw      a0, ITTY_MAP_OFF_LEN(t0)
    j       .Lbi_ok

.Lbi_mhas:
    li      t0, 2; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_MAP; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      a0, 0(s1)
    lw      a1, 4(s1)
    call    itty_map_get            /* a1 = 1 found, 0 missing, >1 ERR_* */
    li      t0, 1
    bgtu    a1, t0, .Lbi_err_a1
    mv      a0, a1
    j       .Lbi_ret_bool

.Lbi_mget:
    li      t0, 2
    bne     s2, t0, .Lbi_err_call
    j       .Lbmg_argc_ok
.Lbi_mgetdef:
    li      t0, 3
    bne     s2, t0, .Lbi_err_call
.Lbmg_argc_ok:
    lw      a0, 0(s1); li a1, ITTY_HDR_MAP; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      a0, 0(s1)
    lw      a1, 4(s1)
    call    itty_map_get            /* a0 = val, a1 = 1 found, 0 missing, >1 ERR_* */
    li      t0, 1
    beq     a1, t0, .Lbi_ok
    bnez    a1, .Lbi_err_a1
    li      t0, 3
    bne     s2, t0, .Lbi_err_domain
    lw      a0, 8(s1)               /* default value */
    j       .Lbi_ok

.Lbi_mset:
    li      t0, 3; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_MAP; call _is_obj_type; beqz a0, .Lbi_err_type
    mv      a0, s0
    lw      a1, 0(s1)
    lw      a2, 4(s1)
    lw      a3, 8(s1)
    call    itty_map_set
    bnez    a1, .Lbi_err_a1
    j       .Lbi_ret_zero

.Lbi_mdel:
    li      t0, 2; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_MAP; call _is_obj_type; beqz a0, .Lbi_err_type
    lw      a0, 0(s1)
    lw      a1, 4(s1)
    call    itty_map_del
    bnez    a1, .Lbi_err_a1
    j       .Lbi_ret_bool

.Lbi_mkeys:
    li      t0, 1; bne s2, t0, .Lbi_err_call
    lw      a0, 0(s1); li a1, ITTY_HDR_MAP; call _is_obj_type; beqz a0, .Lbi_err_type
    mv      a0, s0
    lw      a1, 0(s1)
    call    itty_map_keys
    j       .Lbi_ret

/* === Shared return tails === */
.Lbi_ret_zero:
    li      a0, ITTY_VAL_NULL
    j       .Lbi_ok
.Lbi_ret_true:
    li      a0, ITTY_VAL_TRUE
    j       .Lbi_ok
.Lbi_ret_bool:
    slli    a0, a0, 3
    addi    a0, a0, ITTY_VAL_FALSE
.Lbi_ok:
    li      a1, ITTY_ERR_OK
    j       .Lbi_ret
.Lbi_err_call:
    li      a1, ITTY_ERR_CALL
    j       .Lbi_err_a1
.Lbi_err_type:
    li      a1, ITTY_ERR_TYPE
    j       .Lbi_err_a1
.Lbi_err_domain:
    li      a1, ITTY_ERR_DOMAIN
.Lbi_err_a1:
    li      a0, 0
.Lbi_ret:
    lw      s4, 24(sp)
    lw      s3, 28(sp)
    lw      s2, 32(sp)
    lw      s1, 36(sp)
    lw      s0, 40(sp)
    lw      ra, 44(sp)
    addi    sp, sp, 48
    ret
.size itty_call_builtin, . - itty_call_builtin

.section .rodata.itty_stdlib, "a", @progbits
_str_fun_lit:   .ascii "<fun>"
_str_vec_lit:   .ascii "<vec>"
_str_map_lit:   .ascii "<map>"
_str_true_lit:  .ascii "true"
_str_false_lit: .ascii "false"
_str_null_lit:  .ascii "null"

.balign 4
_bi_jtab:
    /* std (0..33) */
    .word .Lbi_argv     /*  0 */
    .word .Lbi_exit     /*  1 */
    .word .Lbi_print    /*  2 */
    .word .Lbi_isnull   /*  3 */
    .word .Lbi_isbool   /*  4 */
    .word .Lbi_isint    /*  5 */
    .word .Lbi_isstr    /*  6 */
    .word .Lbi_isvec    /*  7 */
    .word .Lbi_ismap    /*  8 */
    .word .Lbi_isfun    /*  9 */
    .word .Lbi_muldiv   /* 10 */
    .word .Lbi_band     /* 11 */
    .word .Lbi_bor      /* 12 */
    .word .Lbi_bxor     /* 13 */
    .word .Lbi_bnot     /* 14 */
    .word .Lbi_shl      /* 15 */
    .word .Lbi_shr_s    /* 16 */
    .word .Lbi_shr_u    /* 17 */
    .word .Lbi_str      /* 18 */
    .word .Lbi_slen     /* 19 */
    .word .Lbi_spush    /* 20 */
    .word .Lbi_spop     /* 21 */
    .word .Lbi_scat     /* 22 */
    .word .Lbi_fmt      /* 23 */
    .word .Lbi_vec      /* 24 */
    .word .Lbi_vlen     /* 25 */
    .word .Lbi_vpush    /* 26 */
    .word .Lbi_vpop     /* 27 */
    .word .Lbi_map      /* 28 */
    .word .Lbi_mlen     /* 29 */
    .word .Lbi_mhas     /* 30 */
    .word .Lbi_mgetdef  /* 31 */
    .word .Lbi_mdel     /* 32 */
    .word .Lbi_mkeys    /* 33 */
    .word .Lbi_fail     /* 34 */
    .word .Lbi_sreserve /* 35 */
    .word .Lbi_sclear   /* 36 */
    .word .Lbi_vreserve /* 37 */
    .word .Lbi_vclear   /* 38 */
    /* opfuncs (39..59) */
    .word .Lbi_eq       /* 34 */
    .word .Lbi_ne       /* 35 */
    .word .Lbi_and      /* 36 */
    .word .Lbi_or       /* 37 */
    .word .Lbi_not      /* 38 */
    .word .Lbi_add      /* 39 */
    .word .Lbi_sub      /* 40 */
    .word .Lbi_mul      /* 41 */
    .word .Lbi_div      /* 42 */
    .word .Lbi_mod      /* 43 */
    .word .Lbi_neg      /* 44 */
    .word .Lbi_lt       /* 45 */
    .word .Lbi_le       /* 46 */
    .word .Lbi_gt       /* 47 */
    .word .Lbi_ge       /* 48 */
    .word .Lbi_sget     /* 49 */
    .word .Lbi_sset     /* 50 */
    .word .Lbi_vget     /* 51 */
    .word .Lbi_vset     /* 52 */
    .word .Lbi_mget     /* 53 */
    .word .Lbi_mset     /* 54 */
