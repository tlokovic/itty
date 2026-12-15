/*
 * ============================================================================
 * Stage 3 Unit Tests — End-to-End Bytecode VM & Stdlib (`itty_vm_test.S`)
 * ============================================================================
 * Compiles real `itty` programs with `itty_compile`, runs them with
 * `itty_vm_run` (reusing the 96 KB scratch arena as VM RAM), captures stdout,
 * and asserts exact exit code and byte-for-byte stdout.
 * ============================================================================
 */

#include "itty_vm.h"
#include "test_harness.h"

.section .bss.itty_vm_test, "aw", @nobits
.balign 16
vm_test_out_len:
    .space  4
vm_test_err_len:
    .space  4
TEST_GUARDED_BUF vm_test_stdout, 512
TEST_GUARDED_BUF vm_test_stderr, 256

.section .rodata.itty_vm_test, "a", @progbits
.balign 4
vm_mock_host_ops:
    .word   _vm_mock_read_file
    .word   _vm_mock_write_stdout
    .word   _vm_mock_write_error
    .word   0
    .word   0

.section .text.test_itty_vm_unit, "ax", @progbits

/* _vm_mock_read_file(a0 = vfs_tbl, a1 = path, a2 = dst, a3 = max) */
.type   _vm_mock_read_file, @function
_vm_mock_read_file:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    mv      s0, a0
    mv      s1, a1
    mv      s2, a2
    mv      s3, a3
.Lvmrf_loop:
    lw      a0, 0(s0)
    beqz    a0, .Lvmrf_nf
    mv      a1, s1
    call    str_eq
    bnez    a0, .Lvmrf_hit
    addi    s0, s0, 12
    j       .Lvmrf_loop
.Lvmrf_hit:
    lw      t0, 4(s0)
    lw      t1, 8(s0)
    bgtu    t1, s3, .Lvmrf_big
    mv      t2, s2
    add     t3, t0, t1
.Lvmrf_cpy:
    bgeu    t0, t3, .Lvmrf_ok
    lbu     t4, 0(t0)
    sb      t4, 0(t2)
    addi    t0, t0, 1
    addi    t2, t2, 1
    j       .Lvmrf_cpy
.Lvmrf_ok:
    mv      a0, t1
    j       .Lvmrf_ret
.Lvmrf_big:
    li      a0, -2
    j       .Lvmrf_ret
.Lvmrf_nf:
    li      a0, -1
.Lvmrf_ret:
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _vm_mock_read_file, . - _vm_mock_read_file

/* _vm_mock_write_stdout(a0 = host_ctx, a1 = bytes_ptr, a2 = len) */
.type   _vm_mock_write_stdout, @function
_vm_mock_write_stdout:
    la      t0, vm_test_out_len
    lw      t1, 0(t0)
    la      t2, vm_test_stdout
    add     t2, t2, t1
    add     t3, a1, a2
    li      t4, 511                 /* leave room for NUL */
.Lvmws_loop:
    bgeu    a1, t3, .Lvmws_done
    bgeu    t1, t4, .Lvmws_done
    lbu     t5, 0(a1)
    sb      t5, 0(t2)
    addi    a1, a1, 1
    addi    t2, t2, 1
    addi    t1, t1, 1
    j       .Lvmws_loop
.Lvmws_done:
    sb      zero, 0(t2)
    sw      t1, 0(t0)
    ret
.size _vm_mock_write_stdout, . - _vm_mock_write_stdout

/* _vm_mock_write_error(a0 = host_ctx, a1 = cstr) */
.type   _vm_mock_write_error, @function
_vm_mock_write_error:
    la      t0, vm_test_err_len
    lw      t1, 0(t0)
    la      t2, vm_test_stderr
    add     t2, t2, t1
    li      t4, 255
.Lvmwe_loop:
    bgeu    t1, t4, .Lvmwe_done
    lbu     t5, 0(a1)
    beqz    t5, .Lvmwe_done
    sb      t5, 0(t2)
    addi    a1, a1, 1
    addi    t2, t2, 1
    addi    t1, t1, 1
    j       .Lvmwe_loop
.Lvmwe_done:
    sb      zero, 0(t2)
    sw      t1, 0(t0)
    ret
.size _vm_mock_write_error, . - _vm_mock_write_error

/* Helper: _compile_and_run(a0 = vfs_tbl, a1 = argc, a2 = argv_ptrs) -> a0 = rc */
.type   _compile_and_run, @function
_compile_and_run:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    mv      s0, a0                  /* vfs_tbl */
    mv      s1, a1                  /* argc */
    mv      s2, a2                  /* argv_ptrs */

    /* Reset stdout & stderr capture */
    la      t0, vm_test_out_len
    sw      zero, 0(t0)
    la      t0, vm_test_stdout
    sb      zero, 0(t0)
    la      t0, vm_test_err_len
    sw      zero, 0(t0)
    la      t0, vm_test_stderr
    sb      zero, 0(t0)

    /* Compile */
    la      a0, vm_mock_host_ops
    mv      a1, s0
    lw      a2, 0(s2)               /* entry_abs_path = argv[0] */
    la      a3, comp_test_out
    li      a4, 8192
    la      a5, comp_test_scratch
    li      a6, 98304
    TEST_CALL itty_compile
    bnez    a1, .Lcar_comp_err

    /* Run VM reusing comp_test_scratch (96 KB) as VM RAM */
    la      a0, vm_mock_host_ops
    mv      a1, s0
    la      a2, comp_test_out
    mv      a3, s1
    mv      a4, s2
    la      a5, comp_test_scratch
    li      a6, 98304
    TEST_CALL itty_vm_run
    j       .Lcar_ret

.Lcar_comp_err:
    mv      a0, a1
.Lcar_ret:
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _compile_and_run, . - _compile_and_run

.global test_itty_vm_unit
.type   test_itty_vm_unit, @function
test_itty_vm_unit:
    addi    sp, sp, -16
    sw      ra, 12(sp)

    la      a0, vm_test_stdout
    li      a1, 512
    call    test_canary_init
    la      a0, vm_test_stderr
    li      a1, 256
    call    test_canary_init

    /* 1. Closures + while per-iteration scope capture + vec/str/fmt */
    la      a0, vm_vfs_1
    li      a1, 1
    la      a2, vm_argv_default
    call    _compile_and_run
    TEST_ASSERT_EQ_IMM a0, 0, lbl_vm1_rc
    la      a0, vm_test_stdout
    la      a1, exp_vm1
    la      a2, lbl_vm1_out
    call    test_assert_streq

    /* 2. Mutual recursion + hoisted vars */
    la      a0, vm_vfs_2
    li      a1, 1
    la      a2, vm_argv_default
    call    _compile_and_run
    TEST_ASSERT_EQ_IMM a0, 0, lbl_vm2_rc
    la      a0, vm_test_stdout
    la      a1, exp_vm2
    la      a2, lbl_vm2_out
    call    test_assert_streq

    /* 3. sys.exit(42) stops execution early */
    la      a0, vm_vfs_3
    li      a1, 1
    la      a2, vm_argv_default
    call    _compile_and_run
    TEST_ASSERT_EQ_IMM a0, 42, lbl_vm3_rc
    la      a0, vm_test_stdout
    la      a1, exp_vm3
    la      a2, lbl_vm3_out
    call    test_assert_streq

    /* 4. argv() shared mutation + scat/fmt */
    la      a0, vm_vfs_4
    li      a1, 3
    la      a2, vm_argv_args
    call    _compile_and_run
    TEST_ASSERT_EQ_IMM a0, 0, lbl_vm4_rc
    la      a0, vm_test_stdout
    la      a1, exp_vm4
    la      a2, lbl_vm4_out
    call    test_assert_streq

    /* 4b. Dot notation: map pseudo-structs + module namespace + shadowing */
    la      a0, vm_vfs_dot
    li      a1, 1
    la      a2, vm_argv_default
    call    _compile_and_run
    TEST_ASSERT_EQ_IMM a0, 0, lbl_vm_dot_rc
    la      a0, vm_test_stdout
    la      a1, exp_vm_dot
    la      a2, lbl_vm_dot_out
    call    test_assert_streq

    /* 5. Implicit ret null on falloff, non-bool if (ERR_TYPE), uninit read (ERR_NAME) */
    la      a0, vm_vfs_falloff
    li      a1, 1
    la      a2, vm_argv_default
    call    _compile_and_run
    TEST_ASSERT_EQ_IMM a0, 0, lbl_vm_falloff
    la      a0, vm_test_stdout
    la      a1, exp_vm_falloff
    la      a2, lbl_vm_falloff_out
    call    test_assert_streq

    la      a0, vm_vfs_iftype
    li      a1, 1
    la      a2, vm_argv_default
    call    _compile_and_run
    TEST_ASSERT_EQ_IMM a0, ITTY_ERR_TYPE, lbl_vm_iftype

    la      a0, vm_vfs_uninit
    li      a1, 1
    la      a2, vm_argv_default
    call    _compile_and_run
    TEST_ASSERT_EQ_IMM a0, ITTY_ERR_NAME, lbl_vm_uninit

    /* 6. Runtime file:line + multi-module backtrace */
    la      a0, vm_vfs_bt
    li      a1, 1
    la      a2, vm_argv_default
    call    _compile_and_run
    TEST_ASSERT_EQ_IMM a0, ITTY_ERR_DOMAIN, lbl_vm_bt_rc
    la      a0, vm_test_stderr
    la      a1, exp_vm_bt
    la      a2, lbl_vm_bt_out
    call    test_assert_streq

    /* 7. White-box: closure-free for loop (20,000 iters w/ body var) -> 0 GC cycles */
    la      a0, vm_vfs_for_reuse
    li      a1, 1
    la      a2, vm_argv_default
    call    _compile_and_run
    TEST_ASSERT_EQ_IMM a0, 0, lbl_vm_for_rc
    la      a0, vm_test_stdout
    la      a1, exp_vm_for_reuse
    la      a2, lbl_vm_for_out
    call    test_assert_streq
    la      t0, comp_test_scratch
    lw      t0, ITTY_GC_OFF_GC_COUNT(t0)
    TEST_ASSERT_EQ_IMM t0, 0, lbl_vm_for_gc

    /* 8. White-box: closure-free while loop (20,000 iters w/ body var) -> 0 GC cycles */
    la      a0, vm_vfs_while_reuse
    li      a1, 1
    la      a2, vm_argv_default
    call    _compile_and_run
    TEST_ASSERT_EQ_IMM a0, 0, lbl_vm_while_rc
    la      a0, vm_test_stdout
    la      a1, exp_vm_for_reuse
    la      a2, lbl_vm_while_out
    call    test_assert_streq
    la      t0, comp_test_scratch
    lw      t0, ITTY_GC_OFF_GC_COUNT(t0)
    TEST_ASSERT_EQ_IMM t0, 0, lbl_vm_while_gc

    /* 9. assert custom message + multiline backtrace */
    la      a0, vm_vfs_assert
    li      a1, 1
    la      a2, vm_argv_default
    call    _compile_and_run
    TEST_ASSERT_EQ_IMM a0, ITTY_ERR_FAIL, lbl_vm_asrt_rc
    la      a0, vm_test_stderr
    la      a1, exp_vm_assert
    la      a2, lbl_vm_asrt_out
    call    test_assert_streq

    /* 10. sreserve/sclear & vreserve/vclear zero-GC reuse */
    la      a0, vm_vfs_cap_reuse
    li      a1, 1
    la      a2, vm_argv_default
    call    _compile_and_run
    TEST_ASSERT_EQ_IMM a0, 0, lbl_vm_cap_rc
    la      a0, vm_test_stdout
    la      a1, exp_vm_cap_reuse
    la      a2, lbl_vm_cap_out
    call    test_assert_streq
    la      t0, comp_test_scratch
    lw      t0, ITTY_GC_OFF_GC_COUNT(t0)
    TEST_ASSERT_EQ_IMM t0, 0, lbl_vm_cap_gc

    la      a0, vm_test_stdout
    li      a1, 512
    la      a2, lbl_vm_canary
    call    test_canary_check
    la      a0, vm_test_stderr
    li      a1, 256
    la      a2, lbl_vm_err_canary
    call    test_canary_check

    la      a0, lbl_vm_suite
    call    test_pass

    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size test_itty_vm_unit, . - test_itty_vm_unit

.section .rodata.itty_vm_test_data, "a", @progbits
vm_path_main:   .asciz "/main.ity"
vm_path_helper: .asciz "/helper.ity"
vm_arg1:        .asciz "hello"
vm_arg2:        .asciz "world"

.balign 4
vm_argv_default:
    .word vm_path_main
vm_argv_args:
    .word vm_path_main
    .word vm_arg1
    .word vm_arg2

src_vm1:
    .ascii "imp \"std\"; imp \"opfuncs\"; var fns = vec(); var i = 0; while (lt(i, 4)) { var c = mul(i, 10); vpush(fns, fun() { ret c; }); i = add(i, 1); } var j = 0; while (lt(j, vlen(fns))) { print(vget(fns, j)(), \",\"); j = add(j, 1); }"
src_vm1_end:
exp_vm1:        .asciz "0,10,20,30,"

src_vm2:
    .ascii "imp \"std\"; imp \"opfuncs\"; var fact = fun(n) { if (le(n, 1)) { ret 1; } ret mul(n, fact(sub(n, 1))); }; var even = fun(n) { if (eq(n, 0)) { ret 1; } ret odd(sub(n, 1)); }; var odd = fun(n) { if (eq(n, 0)) { ret 0; } ret even(sub(n, 1)); }; print(fact(6), \",\", even(10), \",\", odd(11));"
src_vm2_end:
exp_vm2:        .asciz "720,1,1"

src_vm3:
    .ascii "imp \"std\"; print(\"before\"); exit(42); print(\"after\");"
src_vm3_end:
exp_vm3:        .asciz "before"

src_vm4:
    .ascii "imp \"std\"; imp \"opfuncs\"; var a = argv(); sset(vget(a, 1), 0, 88); print(fmt(vlen(a), \":\", scat(vget(argv(), 1), \"-\", vget(argv(), 2))));"
src_vm4_end:
exp_vm4:        .asciz "3:Xello-world"

src_vm_dot:
    .ascii "imp s \"std\"; imp op \"opfuncs\"; var m = s.map(\"a\", 1); m.b = 2; m.a = 10; if (true) { var op = m; op.a = 30; s.print(op.a, \",\"); } s.print(op.add(m.a, m.b), \",\", s.mgetdef(m, \"z\", 9));"
src_vm_dot_end:
exp_vm_dot:     .asciz "30,32,9"

src_vm_falloff: .ascii "imp \"std\"; var f = fun() { var x = 1; }; print(f());"
src_vm_falloff_end:
exp_vm_falloff: .asciz "null"
src_vm_iftype:  .ascii "if (\"\") {}"
src_vm_iftype_end:
src_vm_uninit:  .ascii "var x = x;"
src_vm_uninit_end:

src_vm_bt_main:
    .ascii "imp \"helper.ity\";\nvar top = fun() {\n  ret boom();\n};\ntop();\n"
src_vm_bt_main_end:
src_vm_bt_helper:
    .ascii "var boom = fun() {\n  var x = 1;\n  ret x / 0;\n};\n"
src_vm_bt_helper_end:
exp_vm_bt:
    .asciz "ERROR: ERR_DOMAIN\n  at /helper.ity:3\n  at /main.ity:3\n  at /main.ity:5\n"

src_vm_for_reuse:
    .ascii "imp \"std\"; var s = 0; for (i in 0..20000) { var t = i; s = s + t; } print(s);"
src_vm_for_reuse_end:
src_vm_while_reuse:
    .ascii "imp \"std\"; var i = 0; var s = 0; while (i < 20000) { var t = i; s = s + t; i = i + 1; } print(s);"
src_vm_while_reuse_end:
exp_vm_for_reuse: .asciz "199990000"

src_vm_assert:
    .ascii "var chk = fun(x) {\n  assert(x > 0, \"bad x=\", x);\n};\nchk(-5);\n"
src_vm_assert_end:
exp_vm_assert:
    .asciz "ERROR: ERR_FAIL: bad x=-5\n  at /main.ity:2\n  at /main.ity:4\n"

src_vm_cap_reuse:
    .ascii "imp \"std\"; var s = \"\"; sreserve(s, 32); var v = vec(); vreserve(v, 16); for (i in 0..500) { sclear(s); for (j in 0..32) { spush(s, 65 + (j % 26)); } vclear(v); for (j in 0..16) { vpush(v, i + j); } } print(slen(s), \",\", vlen(v), \",\", v[15]);"
src_vm_cap_reuse_end:
exp_vm_cap_reuse:
    .asciz "32,16,514"

.balign 4
vm_vfs_1:       .word vm_path_main, src_vm1, (src_vm1_end - src_vm1), 0
vm_vfs_2:       .word vm_path_main, src_vm2, (src_vm2_end - src_vm2), 0
vm_vfs_3:       .word vm_path_main, src_vm3, (src_vm3_end - src_vm3), 0
vm_vfs_4:       .word vm_path_main, src_vm4, (src_vm4_end - src_vm4), 0
vm_vfs_dot:     .word vm_path_main, src_vm_dot, (src_vm_dot_end - src_vm_dot), 0
vm_vfs_falloff: .word vm_path_main, src_vm_falloff, (src_vm_falloff_end - src_vm_falloff), 0
vm_vfs_iftype:  .word vm_path_main, src_vm_iftype, (src_vm_iftype_end - src_vm_iftype), 0
vm_vfs_uninit:  .word vm_path_main, src_vm_uninit, (src_vm_uninit_end - src_vm_uninit), 0
vm_vfs_bt:
    .word vm_path_main,   src_vm_bt_main,   (src_vm_bt_main_end - src_vm_bt_main)
    .word vm_path_helper, src_vm_bt_helper, (src_vm_bt_helper_end - src_vm_bt_helper)
    .word 0
vm_vfs_assert:
    .word vm_path_main,   src_vm_assert,    (src_vm_assert_end - src_vm_assert)
    .word 0
vm_vfs_for_reuse:
    .word vm_path_main, src_vm_for_reuse, (src_vm_for_reuse_end - src_vm_for_reuse), 0
vm_vfs_while_reuse:
    .word vm_path_main, src_vm_while_reuse, (src_vm_while_reuse_end - src_vm_while_reuse), 0
vm_vfs_cap_reuse:
    .word vm_path_main, src_vm_cap_reuse, (src_vm_cap_reuse_end - src_vm_cap_reuse), 0

lbl_vm_suite:   .asciz "itty_vm"
lbl_vm1_rc:     .asciz "vm1_rc"
lbl_vm1_out:    .asciz "vm1_out"
lbl_vm2_rc:     .asciz "vm2_rc"
lbl_vm2_out:    .asciz "vm2_out"
lbl_vm3_rc:     .asciz "vm3_rc"
lbl_vm3_out:    .asciz "vm3_out"
lbl_vm4_rc:     .asciz "vm4_rc"
lbl_vm4_out:    .asciz "vm4_out"
lbl_vm_dot_rc:  .asciz "vm_dot_rc"
lbl_vm_dot_out: .asciz "vm_dot_out"
lbl_vm_falloff: .asciz "vm_falloff"
lbl_vm_falloff_out: .asciz "vm_falloff_out"
lbl_vm_iftype:  .asciz "vm_iftype"
lbl_vm_uninit:      .asciz "vm_uninit"
lbl_vm_bt_rc:       .asciz "vm_bt_rc"
lbl_vm_bt_out:      .asciz "vm_bt_out"
lbl_vm_for_rc:      .asciz "vm_for_reuse_rc"
lbl_vm_for_out:     .asciz "vm_for_reuse_out"
lbl_vm_for_gc:      .asciz "vm_for_reuse_gc0"
lbl_vm_while_rc:    .asciz "vm_while_reuse_rc"
lbl_vm_while_out:   .asciz "vm_while_reuse_out"
lbl_vm_while_gc:    .asciz "vm_while_reuse_gc0"
lbl_vm_asrt_rc:     .asciz "vm_assert_rc"
lbl_vm_asrt_out:    .asciz "vm_assert_stderr"
lbl_vm_cap_rc:      .asciz "vm_cap_reuse_rc"
lbl_vm_cap_out:     .asciz "vm_cap_reuse_out"
lbl_vm_cap_gc:      .asciz "vm_cap_reuse_gc0"
lbl_vm_canary:      .asciz "vm_stdout_canary"
lbl_vm_err_canary:  .asciz "vm_stderr_canary"
