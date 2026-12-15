/*
 * ============================================================================
 * Stage 2b Unit Tests — DFS Loader, Parser, Resolver & ITBC (`itty_compile_test.S`)
 * ============================================================================
 */

#include "itty_comp.h"
#include "test_harness.h"

.section .bss.itty_compile_test, "aw", @nobits
.balign 16
.global comp_test_out
.global comp_test_scratch
TEST_GUARDED_BUF comp_test_out, 8192
TEST_GUARDED_BUF comp_test_scratch, 98304   /* 96 KB */
comp_test_err_len:
    .space  4
TEST_GUARDED_BUF comp_test_stderr, 128

.section .rodata.itty_compile_test, "a", @progbits
.balign 4
mock_host_ops:
    .word   _mock_read_file
    .word   0
    .word   _mock_write_error
    .word   0
    .word   0

/* ----------------------------------------------------------------------------
 * Mock VFS read_file(a0 = vfs_table_ptr, a1 = abs_path, a2 = dst, a3 = max)
 *   vfs_table is array of { path_cstr, content_ptr, content_len } terminated by 0.
 * ---------------------------------------------------------------------------- */
.section .text.test_itty_compile_unit, "ax", @progbits
.type   _mock_read_file, @function
_mock_read_file:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)

    mv      s0, a0                  /* table ptr */
    mv      s1, a1                  /* target path */
    mv      s2, a2                  /* dst */
    mv      s3, a3                  /* max */

.Lmrf_loop:
    lw      a0, 0(s0)
    beqz    a0, .Lmrf_not_found
    mv      a1, s1
    call    str_eq
    bnez    a0, .Lmrf_hit
    addi    s0, s0, 12
    j       .Lmrf_loop

.Lmrf_hit:
    lw      t0, 4(s0)               /* content_ptr */
    lw      t1, 8(s0)               /* content_len */
    bgtu    t1, s3, .Lmrf_too_big
    mv      t2, s2
    add     t3, t0, t1
.Lmrf_cpy:
    bgeu    t0, t3, .Lmrf_ok
    lbu     t4, 0(t0)
    sb      t4, 0(t2)
    addi    t0, t0, 1
    addi    t2, t2, 1
    j       .Lmrf_cpy
.Lmrf_ok:
    mv      a0, t1
    j       .Lmrf_ret
.Lmrf_too_big:
    li      a0, -2
    j       .Lmrf_ret
.Lmrf_not_found:
    li      a0, -1
.Lmrf_ret:
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _mock_read_file, . - _mock_read_file

/* _mock_write_error(a0 = host_ctx, a1 = cstr) */
.type   _mock_write_error, @function
_mock_write_error:
    la      t0, comp_test_err_len
    lw      t1, 0(t0)
    la      t2, comp_test_stderr
    add     t2, t2, t1
    li      t4, 127
.Lmwe_loop:
    bgeu    t1, t4, .Lmwe_done
    lbu     t5, 0(a1)
    beqz    t5, .Lmwe_done
    sb      t5, 0(t2)
    addi    a1, a1, 1
    addi    t2, t2, 1
    addi    t1, t1, 1
    j       .Lmwe_loop
.Lmwe_done:
    sb      zero, 0(t2)
    sw      t1, 0(t0)
    ret
.size _mock_write_error, . - _mock_write_error

/* Helper: _run_compile(a0 = vfs_tbl, a1 = entry_path) -> (a0 = size, a1 = err) */
.type   _run_compile, @function
_run_compile:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    la      t0, comp_test_err_len
    sw      zero, 0(t0)
    la      t0, comp_test_stderr
    sb      zero, 0(t0)
    mv      a2, a1                  /* entry_path */
    mv      a1, a0                  /* host_ctx = vfs_tbl */
    la      a0, mock_host_ops
    la      a3, comp_test_out
    li      a4, 8192
    la      a5, comp_test_scratch
    li      a6, 98304
    TEST_CALL itty_compile
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _run_compile, . - _run_compile

.global test_itty_compile_unit
.type   test_itty_compile_unit, @function
test_itty_compile_unit:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)

    la      a0, comp_test_out
    li      a1, 8192
    call    test_canary_init
    la      a0, comp_test_scratch
    li      a1, 98304
    call    test_canary_init
    la      a0, comp_test_stderr
    li      a1, 128
    call    test_canary_init

    /* 1. Multi-module DFS post-order + ./sub/../a.ity dedup + prefixed imports + closures */
    la      a0, vfs_multi
    la      a1, path_main
    call    _run_compile
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_multi_ok
    TEST_ASSERT_NEZ a0, lbl_multi_sz

    la      s0, comp_test_out
    lw      t0, ITBC_HDR_OFF_MAGIC(s0)
    TEST_ASSERT_EQ_IMM t0, ITBC_MAGIC, lbl_magic
    lw      t0, ITBC_HDR_OFF_NUM_MODS(s0)
    TEST_ASSERT_EQ_IMM t0, 3, lbl_num_mods      /* b.ity, a.ity, main.ity */
    lw      t0, ITBC_HDR_OFF_NUM_FNS(s0)
    TEST_ASSERT_EQ_IMM t0, 1, lbl_num_fns

    /* 2. Missing file -> ERR_LOAD */
    la      a0, vfs_missing
    la      a1, path_main
    call    _run_compile
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_LOAD, lbl_err_missing

    /* 3. Import cycle (main -> a -> main) -> ERR_LOAD */
    la      a0, vfs_cycle
    la      a1, path_main
    call    _run_compile
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_LOAD, lbl_err_cycle

    /* 4. Syntax error in later module beats ERR_NAME in earlier module */
    la      a0, vfs_syn_beats_name
    la      a1, path_main
    call    _run_compile
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_SYNTAX, lbl_syn_beats_name

    /* 5. Syntax error: imp after stmt -> ERR_SYNTAX */
    la      a0, vfs_imp_after
    la      a1, path_main
    call    _run_compile
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_SYNTAX, lbl_imp_after

    /* 6. Duplicate var in same scope -> ERR_NAME */
    la      a0, vfs_dup_var
    la      a1, path_main
    call    _run_compile
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_NAME, lbl_dup_var

    /* 7. Module-scope var collides with imported binding -> ERR_NAME */
    la      a0, vfs_imp_collide
    la      a1, path_main
    call    _run_compile
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_NAME, lbl_imp_collide

    /* 8. Assign to read-only imported binding -> ERR_NAME */
    la      a0, vfs_imp_assign
    la      a1, path_main
    call    _run_compile
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_NAME, lbl_imp_assign

    /* 9. Private '_' symbol hidden even with prefix -> ERR_NAME */
    la      a0, vfs_priv_hide
    la      a1, path_main
    call    _run_compile
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_NAME, lbl_priv_hide

    /* 10. Top-level ret -> ERR_CALL */
    la      a0, vfs_top_ret
    la      a1, path_main
    call    _run_compile
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_CALL, lbl_top_ret

    /* 10b. Module namespace errors: bare alias, export assign, dup alias, paren dot LHS */
    la      a0, vfs_bare_alias
    la      a1, path_main
    call    _run_compile
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_NAME, lbl_bare_alias

    la      a0, vfs_mod_assign
    la      a1, path_main
    call    _run_compile
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_NAME, lbl_mod_assign

    la      a0, vfs_dup_alias
    la      a1, path_main
    call    _run_compile
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_NAME, lbl_dup_alias

    la      a0, vfs_paren_dot
    la      a1, path_main
    call    _run_compile
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_SYNTAX, lbl_paren_dot

    /* 10c. Compile-time file:line diagnostic on Phase 2 ERR_NAME */
    la      a0, vfs_err_loc
    la      a1, path_main
    call    _run_compile
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_NAME, lbl_err_loc_rc
    la      a0, comp_test_stderr
    la      a1, exp_err_loc
    la      a2, lbl_err_loc_msg
    call    test_assert_streq

    /* 11. Check buffer canaries */
    /* 16. Built-in integer constant table lookup & Phase-2 patching */
    la      a0, test_const_tbl
    la      a1, test_cn_neg
    li      a2, 9
    call    comp_lookup_const_tbl
    TEST_ASSERT_EQ_IMM a0, 1, lbl_ct_hit1
    TEST_ASSERT_EQ_IMM a1, -128, lbl_ct_val1

    la      a0, test_const_tbl
    la      a1, test_cn_big
    li      a2, 3
    call    comp_lookup_const_tbl
    TEST_ASSERT_EQ_IMM a0, 1, lbl_ct_hit2
    li      t0, 921600
    TEST_ASSERT_EQ a1, t0, lbl_ct_val2

    la      a0, test_const_tbl
    la      a1, test_cn_miss
    li      a2, 4
    call    comp_lookup_const_tbl
    TEST_ASSERT_EQ_IMM a0, 0, lbl_ct_miss

    /* Set up minimal CompCtx cints table inside comp_test_scratch */
    la      s0, comp_test_scratch
    addi    t0, s0, 256
    sw      t0, COMP_OFF_CINTS(s0)
    sw      zero, COMP_OFF_NUM_CINTS(s0)

    /* Small int (-128) -> OP_CONST_I8 + OP_NOP, 0 cints */
    mv      a0, s0
    la      a1, comp_test_out
    li      a2, -128
    call    comp_patch_const_int
    TEST_ASSERT_EQ_IMM a0, 0, lbl_cp_i8_rc
    la      t0, comp_test_out
    lbu     t1, 0(t0)
    TEST_ASSERT_EQ_IMM t1, OP_CONST_I8, lbl_cp_i8_op
    lb      t1, 1(t0)
    TEST_ASSERT_EQ_IMM t1, -128, lbl_cp_i8_val
    lbu     t1, 2(t0)
    TEST_ASSERT_EQ_IMM t1, OP_NOP, lbl_cp_i8_nop
    lw      t1, COMP_OFF_NUM_CINTS(s0)
    TEST_ASSERT_EQ_IMM t1, 0, lbl_cp_i8_nc

    /* Large int (921600) -> OP_CONST_INT idx=0, num_cints=1, deduplicated on 2nd call */
    mv      a0, s0
    la      a1, comp_test_out
    li      a2, 921600
    call    comp_patch_const_int
    TEST_ASSERT_EQ_IMM a0, 0, lbl_cp_big_rc
    la      t0, comp_test_out
    lbu     t1, 0(t0)
    TEST_ASSERT_EQ_IMM t1, OP_CONST_INT, lbl_cp_big_op
    lbu     t1, 1(t0)
    TEST_ASSERT_EQ_IMM t1, 0, lbl_cp_big_idx
    lw      t1, COMP_OFF_NUM_CINTS(s0)
    TEST_ASSERT_EQ_IMM t1, 1, lbl_cp_big_nc

    mv      a0, s0
    la      a1, comp_test_out
    li      a2, 921600
    call    comp_patch_const_int
    TEST_ASSERT_EQ_IMM a0, 0, lbl_cp_dedup_rc
    lw      t1, COMP_OFF_NUM_CINTS(s0)
    TEST_ASSERT_EQ_IMM t1, 1, lbl_cp_dedup_nc

    la      a0, comp_test_out
    li      a1, 8192
    la      a2, lbl_out_canary
    call    test_canary_check
    la      a0, comp_test_scratch
    li      a1, 98304
    la      a2, lbl_scr_canary
    call    test_canary_check

    la      a0, lbl_comp_suite
    call    test_pass

    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size test_itty_compile_unit, . - test_itty_compile_unit

.section .rodata.itty_compile_test_data, "a", @progbits
path_main:      .asciz "/main.ity"
path_a:         .asciz "/a.ity"
path_b:         .asciz "/b.ity"

/* Test 1: multi-module + dedup + hoisted var + closure + module namespace */
src_m1_main:
    .ascii "imp s \"std\"; imp \"a.ity\"; imp a2 \"./sub/../a.ity\"; var f = fun(n) { if (n) { ret x; } else { ret a2.x; } }; var k = f(1); s.print(k, late); var late = 42;"
src_m1_main_end:
src_m1_a:
    .ascii "imp \"b.ity\"; var x = y;"
src_m1_a_end:
src_m1_b:
    .ascii "var y = 10;"
src_m1_b_end:

/* Test 2: missing */
src_m2_main:    .ascii "imp \"nope.ity\";"
src_m2_main_end:

/* Test 3: cycle */
src_m3_main:    .ascii "imp \"a.ity\";"
src_m3_main_end:
src_m3_a:       .ascii "imp \"main.ity\";"
src_m3_a_end:

/* Test 4: syntax error in b.ity beats duplicate var in a.ity */
src_m4_main:    .ascii "imp \"a.ity\"; imp \"b.ity\";"
src_m4_main_end:
src_m4_a:       .ascii "var x = 1; var x = 2;"
src_m4_a_end:
src_m4_b:       .ascii "var z = ;"
src_m4_b_end:

/* Test 5..10 */
src_m5_main:    .ascii "var x = 1; imp \"std\";"
src_m5_main_end:
src_m6_main:    .ascii "var x = 1; var x = 2;"
src_m6_main_end:
src_m7_main:    .ascii "imp \"std\"; var print = 1;"
src_m7_main_end:
src_m8_main:    .ascii "imp \"a.ity\"; x = 2;"
src_m8_main_end:
src_m8_a:       .ascii "var x = 1;"
src_m8_a_end:
src_m9_main:    .ascii "imp p \"a.ity\"; var z = p._priv;"
src_m9_main_end:
src_m9_a:       .ascii "var _priv = 1;"
src_m9_a_end:
src_m10_main:   .ascii "if (1) { ret 0; }"
src_m10_main_end:
src_m11_main:   .ascii "imp p \"a.ity\"; var z = p;"
src_m11_main_end:
src_m12_main:   .ascii "imp p \"a.ity\"; p.x = 2;"
src_m12_main_end:
src_m13_main:   .ascii "imp p \"a.ity\"; imp p \"b.ity\";"
src_m13_main_end:
src_m14_main:   .ascii "imp \"std\"; var m = map(); (m.a) = 1;"
src_m14_main_end:
src_m15_main:   .ascii "var a = 1;\nvar b = 2;\nvar c = nope;\n"
src_m15_main_end:
exp_err_loc:    .asciz "ERROR: ERR_NAME\n  at /main.ity:3\n"

.balign 4
vfs_multi:
    .word path_main, src_m1_main, (src_m1_main_end - src_m1_main)
    .word path_a,    src_m1_a,    (src_m1_a_end - src_m1_a)
    .word path_b,    src_m1_b,    (src_m1_b_end - src_m1_b)
    .word 0
vfs_missing:
    .word path_main, src_m2_main, (src_m2_main_end - src_m2_main)
    .word 0
vfs_cycle:
    .word path_main, src_m3_main, (src_m3_main_end - src_m3_main)
    .word path_a,    src_m3_a,    (src_m3_a_end - src_m3_a)
    .word 0
vfs_syn_beats_name:
    .word path_main, src_m4_main, (src_m4_main_end - src_m4_main)
    .word path_a,    src_m4_a,    (src_m4_a_end - src_m4_a)
    .word path_b,    src_m4_b,    (src_m4_b_end - src_m4_b)
    .word 0
vfs_imp_after:
    .word path_main, src_m5_main, (src_m5_main_end - src_m5_main)
    .word 0
vfs_dup_var:
    .word path_main, src_m6_main, (src_m6_main_end - src_m6_main)
    .word 0
vfs_imp_collide:
    .word path_main, src_m7_main, (src_m7_main_end - src_m7_main)
    .word 0
vfs_imp_assign:
    .word path_main, src_m8_main, (src_m8_main_end - src_m8_main)
    .word path_a,    src_m8_a,    (src_m8_a_end - src_m8_a)
    .word 0
vfs_priv_hide:
    .word path_main, src_m9_main, (src_m9_main_end - src_m9_main)
    .word path_a,    src_m9_a,    (src_m9_a_end - src_m9_a)
    .word 0
vfs_top_ret:
    .word path_main, src_m10_main, (src_m10_main_end - src_m10_main)
    .word 0
vfs_bare_alias:
    .word path_main, src_m11_main, (src_m11_main_end - src_m11_main)
    .word path_a,    src_m8_a,     (src_m8_a_end - src_m8_a)
    .word 0
vfs_mod_assign:
    .word path_main, src_m12_main, (src_m12_main_end - src_m12_main)
    .word path_a,    src_m8_a,     (src_m8_a_end - src_m8_a)
    .word 0
vfs_dup_alias:
    .word path_main, src_m13_main, (src_m13_main_end - src_m13_main)
    .word path_a,    src_m8_a,     (src_m8_a_end - src_m8_a)
    .word path_b,    src_m1_b,     (src_m1_b_end - src_m1_b)
    .word 0
vfs_paren_dot:
    .word path_main, src_m14_main, (src_m14_main_end - src_m14_main)
    .word 0
vfs_err_loc:
    .word path_main, src_m15_main, (src_m15_main_end - src_m15_main)
    .word 0

lbl_comp_suite:     .asciz "itty_compile"
lbl_multi_ok:       .asciz "comp_multi_ok"
lbl_multi_sz:       .asciz "comp_multi_sz"
lbl_magic:          .asciz "comp_magic"
lbl_num_mods:       .asciz "comp_num_mods"
lbl_num_fns:        .asciz "comp_num_fns"
lbl_err_missing:    .asciz "comp_err_missing"
lbl_err_cycle:      .asciz "comp_err_cycle"
lbl_syn_beats_name: .asciz "comp_syn_beats_name"
lbl_imp_after:      .asciz "comp_imp_after"
lbl_dup_var:        .asciz "comp_dup_var"
lbl_imp_collide:    .asciz "comp_imp_collide"
lbl_imp_assign:     .asciz "comp_imp_assign"
lbl_priv_hide:      .asciz "comp_priv_hide"
lbl_top_ret:        .asciz "comp_top_ret"
lbl_bare_alias:     .asciz "comp_bare_alias"
lbl_mod_assign:     .asciz "comp_mod_assign"
lbl_dup_alias:      .asciz "comp_dup_alias"
lbl_paren_dot:      .asciz "comp_paren_dot"
lbl_err_loc_rc:     .asciz "comp_err_loc_rc"
lbl_err_loc_msg:    .asciz "comp_err_loc_msg"
lbl_out_canary:     .asciz "comp_out_canary"
lbl_scr_canary:     .asciz "comp_scr_canary"

test_const_tbl:
    .byte 9; .ascii "NEG_SMALL"; .byte 0x80, 0xFF, 0xFF, 0xFF
    .byte 3; .ascii "BIG";       .byte 0x00, 0x10, 0x0E, 0x00   /* 921600 */
    .byte 0
test_cn_neg:        .ascii "NEG_SMALL"
test_cn_big:        .ascii "BIG"
test_cn_miss:       .ascii "NOPE"
lbl_ct_hit1:        .asciz "ct_hit1"
lbl_ct_val1:        .asciz "ct_val1"
lbl_ct_hit2:        .asciz "ct_hit2"
lbl_ct_val2:        .asciz "ct_val2"
lbl_ct_miss:        .asciz "ct_miss"
lbl_cp_i8_rc:       .asciz "cp_i8_rc"
lbl_cp_i8_op:       .asciz "cp_i8_op"
lbl_cp_i8_val:      .asciz "cp_i8_val"
lbl_cp_i8_nop:      .asciz "cp_i8_nop"
lbl_cp_i8_nc:       .asciz "cp_i8_nc"
lbl_cp_big_rc:      .asciz "cp_big_rc"
lbl_cp_big_op:      .asciz "cp_big_op"
lbl_cp_big_idx:     .asciz "cp_big_idx"
lbl_cp_big_nc:      .asciz "cp_big_nc"
lbl_cp_dedup_rc:    .asciz "cp_dedup_rc"
lbl_cp_dedup_nc:    .asciz "cp_dedup_nc"
