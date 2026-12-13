/*
 * ============================================================================
 * Itty Virtual Machine — Iterative Bytecode Interpreter (`itty_vm.S`)
 * ============================================================================
 * Public entry point:
 *   itty_vm_run(a0 = host_ops, a1 = host_ctx, a2 = itbc_blob,
 *               a3 = argc, a4 = argv_ptrs, a5 = ram_base, a6 = ram_size)
 *     -> a0 = exit_code (0, sys.exit(code), or 1..8 on ERR_*)
 *
 * Also exports `itty_vm_unwind(a0 = vm, a1 = exit_code)` for `sys.exit` and
 * fatal error unwinding.
 *
 * Reference: oasis32/README.md §3, §5.4, §6
 * ============================================================================
 */

#include "itty_vm.h"

/* ----------------------------------------------------------------------------
 * itty_vm_unwind(a0 = vm, a1 = exit_code) — does not return to caller
 *   Restores `itty_vm_run`'s saved frame and returns `exit_code` in `a0`.
 * ---------------------------------------------------------------------------- */
.section .text.itty_vm_run, "ax", @progbits
.global itty_vm_unwind
.type   itty_vm_unwind, @function
itty_vm_unwind:
    addi    t0, a0, VM_OFF_JMPBUF
    mv      a0, a1
    lw      ra,  0(t0)
    lw      sp,  4(t0)
    lw      s0,  8(t0)
    lw      s1, 12(t0)
    lw      s2, 16(t0)
    lw      s3, 20(t0)
    lw      s4, 24(t0)
    lw      s5, 28(t0)
    lw      s6, 32(t0)
    lw      s7, 36(t0)
    lw      s8, 40(t0)
    lw      s9, 44(t0)
    lw      s10, 48(t0)
    lw      s11, 52(t0)
    ret
.size itty_vm_unwind, . - itty_vm_unwind


/* Internal helper: _vm_alloc_env(a0 = vm, a1 = parent_env_or_0, a2 = n_slots)
 *   Note: `a1` is NOT used directly if GC happens; caller stores parent after!
 *   Actually: allocates Env with (1 + n_slots) words, fills slots with VAL_UNINIT.
 *   Returns (a0 = env_val, a1 = err).
 */
.type   _vm_alloc_env, @function
_vm_alloc_env:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    mv      s0, a2                  /* n_slots */

    addi    t0, s0, 1               /* count = 1 + n_slots */
    slli    a1, t0, ITTY_HDR_CNT_SHIFT
    ori     a1, a1, ITTY_HDR_ENV
    slli    a2, t0, 2
    addi    a2, a2, 11
    andi    a2, a2, -8              /* aligned_size */
    call    itty_alloc_obj
    bnez    a1, .Lvae_ret

    /* Fill slot[0..n_slots-1] with ITTY_VAL_UNINIT */
    beqz    s0, .Lvae_ok
    addi    t0, a0, ITTY_ENV_OFF_SLOTS
    slli    t1, s0, 2
    add     t1, t0, t1
    li      t2, ITTY_VAL_UNINIT
.Lvae_fill:
    sw      t2, 0(t0)
    addi    t0, t0, 4
    bltu    t0, t1, .Lvae_fill

.Lvae_ok:
    li      a1, ITTY_ERR_OK
.Lvae_ret:
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _vm_alloc_env, . - _vm_alloc_env


/* ----------------------------------------------------------------------------
 * Public: itty_vm_run(a0 = host_ops, a1 = host_ctx, a2 = itbc_blob,
 *                     a3 = argc, a4 = argv_ptrs, a5 = ram_base, a6 = ram_size)
 *   -> a0 = exit_code
 * ---------------------------------------------------------------------------- */
.global itty_vm_run
.type   itty_vm_run, @function
itty_vm_run:
    /* Validate ITBC magic */
    lw      t0, ITBC_HDR_OFF_MAGIC(a2)
    li      t1, ITBC_MAGIC
    bne     t0, t1, .Lvm_bad_load

    /* Align ram_base up to 16 bytes for VmCtx */
    add     t1, a5, a6              /* ram_end */
    addi    t0, a5, 15
    andi    t0, t0, -16             /* vm = aligned ram_base */
    sub     t2, t1, t0
    li      t3, (VM_CTX_SIZE + VM_VSTACK_BYTES_SMALL + VM_CSTACK_BYTES_SMALL + 256)
    bltu    t2, t3, .Lvm_early_oom

    /* Save unwind jmpbuf into vm->abort_jmpbuf */
    addi    t3, t0, VM_OFF_JMPBUF
    sw      ra,  0(t3)
    sw      sp,  4(t3)
    sw      s0,  8(t3)
    sw      s1, 12(t3)
    sw      s2, 16(t3)
    sw      s3, 20(t3)
    sw      s4, 24(t3)
    sw      s5, 28(t3)
    sw      s6, 32(t3)
    sw      s7, 36(t3)
    sw      s8, 40(t3)
    sw      s9, 44(t3)
    sw      s10, 48(t3)
    sw      s11, 52(t3)

    mv      s0, t0                  /* s0 = vm (== gc_ctx) */
    mv      s7, a3                  /* argc */
    mv      s8, a4                  /* argv_ptrs */
    mv      s9, t1                  /* ram_end */

    /* Zero fixed root block (cur_env, argv_vec, mod_envs[0..63]) */
    addi    t4, s0, VM_OFF_ROOTS_BASE
    addi    t5, s0, VM_CTX_SIZE
.Lvm_zroots:
    sw      zero, 0(t4)
    addi    t4, t4, 4
    bltu    t4, t5, .Lvm_zroots

    sw      a0, VM_OFF_HOST_OPS(s0)
    sw      a1, VM_OFF_HOST_CTX(s0)
    sw      a2, VM_OFF_BLOB_BASE(s0)

    lw      t4, ITBC_HDR_OFF_CODE_OFF(a2)
    add     t4, a2, t4
    sw      t4, VM_OFF_CODE_BASE(s0)
    lw      t4, ITBC_HDR_OFF_FNS_OFF(a2)
    add     t4, a2, t4
    sw      t4, VM_OFF_FNS_BASE(s0)
    lw      t4, ITBC_HDR_OFF_CINTS_OFF(a2)
    add     t4, a2, t4
    sw      t4, VM_OFF_CINTS_BASE(s0)
    lw      t4, ITBC_HDR_OFF_CSTRS_OFF(a2)
    add     t4, a2, t4
    sw      t4, VM_OFF_CSTRS_BASE(s0)

    li      t4, VM_YIELD_INTERVAL
    sw      t4, VM_OFF_YIELD_CNT(s0)

    /* Choose stack sizes based on available arena (large if >= 32 KB) */
    sub     t2, s9, s0
    li      t3, 32768
    li      t4, VM_VSTACK_BYTES_SMALL
    li      t5, VM_CSTACK_BYTES_SMALL
    bltu    t2, t3, .Lvm_carve
    li      t4, VM_VSTACK_BYTES_LARGE
    li      t5, VM_CSTACK_BYTES_LARGE

.Lvm_carve:
    addi    s2, s0, VM_CTX_SIZE     /* vstack_base */
    add     s4, s2, t4              /* vstack_limit */
    mv      s3, s4                  /* cstack_base */
    add     s5, s3, t5              /* cstack_limit */
    sw      s4, VM_OFF_VSTACK_LIMIT(s0)
    sw      s5, VM_OFF_CSTACK_LIMIT(s0)

    /* Initialize Cheney GC over [cstack_limit, ram_end) */
    mv      a0, s0
    mv      a1, s5
    sub     a2, s9, s5
    call    itty_gc_init

    /* Wire root block, vstack, and cstack into gc_ctx */
    addi    t0, s0, VM_OFF_ROOTS_BASE
    sw      t0, ITTY_GC_OFF_ROOTS_PTR(s0)
    lw      t1, VM_OFF_BLOB_BASE(s0)
    lw      t2, ITBC_HDR_OFF_NUM_MODS(t1)
    addi    t2, t2, 2               /* cur_env + argv_vec + mod_envs[0..N-1] */
    sw      t2, ITTY_GC_OFF_ROOTS_COUNT(s0)
    sw      s2, ITTY_GC_OFF_VSTACK_BASE(s0)
    sw      s2, ITTY_GC_OFF_VSTACK_PTR(s0)
    sw      s3, ITTY_GC_OFF_CSTACK_BASE(s0)
    sw      s3, ITTY_GC_OFF_CSTACK_PTR(s0)

    /* Build shared argv vector (Vec of Strs) in root_argv_vec */
    mv      a0, s0
    mv      a1, s7                  /* argc */
    call    itty_vec_new
    bnez    a1, .Lvm_fatal_a1
    sw      a0, VM_OFF_ARGV_VEC(s0)

    li      s10, 0                  /* i = 0 */
.Lvm_argv_loop:
    bgeu    s10, s7, .Lvm_mod_envs
    slli    t0, s10, 2
    add     t0, s8, t0
    lw      s11, 0(t0)              /* argv[i] cstr */
    mv      a0, s11
    call    str_len
    mv      s6, a0                  /* len */

    mv      a0, s0
    mv      a1, s6
    li      a2, 0
    call    itty_str_new
    bnez    a1, .Lvm_fatal_a1

    /* Copy bytes from argv[i] into Str's RawBuf */
    beqz    s6, .Lvm_argv_push
    lw      t0, ITTY_STR_OFF_BUF(a0)
    addi    t0, t0, ITTY_RAWBUF_OFF_DATA
    mv      t1, s11
    add     t2, t1, s6
.Lvm_acpy:
    lbu     t3, 0(t1)
    sb      t3, 0(t0)
    addi    t1, t1, 1
    addi    t0, t0, 1
    bltu    t1, t2, .Lvm_acpy

.Lvm_argv_push:
    mv      a2, a0                  /* elem = Str */
    mv      a0, s0
    lw      a1, VM_OFF_ARGV_VEC(s0)
    call    itty_vec_push
    bnez    a1, .Lvm_fatal_a1
    sw      a0, VM_OFF_ARGV_VEC(s0)
    addi    s10, s10, 1
    j       .Lvm_argv_loop

    /* Pre-allocate per-module Env frames (root_mod_envs[0..num_mods-1]) */
.Lvm_mod_envs:
    lw      t0, VM_OFF_BLOB_BASE(s0)
    lw      s7, ITBC_HDR_OFF_NUM_MODS(t0)
    lw      t1, ITBC_HDR_OFF_MODS_OFF(t0)
    add     s8, t0, t1              /* s8 = ModMeta[] */
    li      s10, 0
.Lvm_me_loop:
    bgeu    s10, s7, .Lvm_exec_mods
    slli    t0, s10, 3              /* * ITBC_MOD_SIZE (8) */
    add     t0, s8, t0
    lw      a2, ITBC_MOD_OFF_VAR_COUNT(t0)
    mv      a0, s0
    call    _vm_alloc_env
    bnez    a1, .Lvm_fatal_a1
    li      t1, ITTY_VAL_EMPTY_BUF
    sw      t1, ITTY_ENV_OFF_PARENT(a0)
    slli    t1, s10, 2
    addi    t2, s0, VM_OFF_MOD_ENVS
    add     t2, t2, t1
    sw      a0, 0(t2)
    addi    s10, s10, 1
    j       .Lvm_me_loop

    /* Execute each module in DFS post-order (0 .. num_mods-1) */
.Lvm_exec_mods:
    la      s6, _vm_op_jtab
    li      s10, 0
.Lvm_mod_run:
    bgeu    s10, s7, .Lvm_done_ok
    slli    t0, s10, 2
    addi    t1, s0, VM_OFF_MOD_ENVS
    add     t1, t1, t0
    lw      t2, 0(t1)
    sw      t2, VM_OFF_CUR_ENV(s0)

    slli    t0, s10, 3
    add     t0, s8, t0
    lw      t1, ITBC_MOD_OFF_ENTRY_IP(t0)
    lw      t2, VM_OFF_CODE_BASE(s0)
    add     s1, t2, t1              /* ip = code_base + entry_ip */

    /* === Main Bytecode Fetch-Dispatch Loop === */
.Lvm_next:
    lbu     t0, 0(s1)
    addi    s1, s1, 1
    slli    t0, t0, 2
    add     t0, s6, t0
    lw      t0, 0(t0)
    jr      t0

/* --- Opcodes --- */
.Lop_nop:
    j       .Lvm_next

.Lop_pop:
    addi    s2, s2, -4
    j       .Lvm_next

.Lop_pop_env:
    lw      t0, VM_OFF_CUR_ENV(s0)
    lw      t0, ITTY_ENV_OFF_PARENT(t0)
    sw      t0, VM_OFF_CUR_ENV(s0)
    j       .Lvm_next

.Lop_ret:
    addi    s2, s2, -4
    lw      t0, 0(s2)               /* return value */
    addi    s3, s3, -ITTY_CFRAME_SIZE
    lw      s1, ITTY_CFRAME_OFF_IP(s3)
    lw      t1, ITTY_CFRAME_OFF_ENV(s3)
    sw      t1, VM_OFF_CUR_ENV(s0)
    sw      t0, 0(s2)
    addi    s2, s2, 4
    j       .Lvm_next

.Lop_falloff:
    li      a1, ITTY_ERR_CALL
    j       .Lvm_fatal_a1

.Lop_halt_mod:
    addi    s10, s10, 1
    j       .Lvm_mod_run

.Lop_const_i8:
    lb      t0, 0(s1)
    addi    s1, s1, 1
    slli    t0, t0, 1
    bgeu    s2, s4, .Lvm_oom
    sw      t0, 0(s2)
    addi    s2, s2, 4
    j       .Lvm_next

.Lop_const_int:
    lbu     t0, 0(s1)
    lbu     t1, 1(s1)
    addi    s1, s1, 2
    slli    t1, t1, 8
    or      t0, t0, t1
    slli    t0, t0, 2
    lw      t2, VM_OFF_CINTS_BASE(s0)
    add     t2, t2, t0
    lw      t0, 0(t2)
    bgeu    s2, s4, .Lvm_oom
    sw      t0, 0(s2)
    addi    s2, s2, 4
    j       .Lvm_next

.Lop_const_str:
    bgeu    s2, s4, .Lvm_oom
    lbu     t0, 0(s1)
    lbu     t1, 1(s1)
    addi    s1, s1, 2
    slli    t1, t1, 8
    or      t0, t0, t1
    slli    t0, t0, 3               /* * ITBC_STR_SIZE (8) */
    lw      t2, VM_OFF_CSTRS_BASE(s0)
    add     t2, t2, t0
    lw      s11, ITBC_STR_OFF_DATA_OFF(t2)
    lw      t3, ITBC_STR_OFF_LEN(t2)

    /* Sync stacks before GC-capable allocation */
    sw      s2, ITTY_GC_OFF_VSTACK_PTR(s0)
    sw      s3, ITTY_GC_OFF_CSTACK_PTR(s0)
    mv      a0, s0
    mv      a1, t3
    li      a2, 0
    call    itty_str_new
    bnez    a1, .Lvm_fatal_a1

    lw      t3, ITTY_STR_OFF_LEN(a0)
    srli    t3, t3, 1               /* len_raw */
    beqz    t3, .Lcs_push
    lw      t0, VM_OFF_BLOB_BASE(s0)
    add     t0, t0, s11             /* src */
    lw      t1, ITTY_STR_OFF_BUF(a0)
    addi    t1, t1, ITTY_RAWBUF_OFF_DATA /* dst */
    add     t2, t0, t3              /* src_end */
.Lcs_cpy:
    lbu     t4, 0(t0)
    sb      t4, 0(t1)
    addi    t0, t0, 1
    addi    t1, t1, 1
    bltu    t0, t2, .Lcs_cpy
.Lcs_push:
    sw      a0, 0(s2)
    addi    s2, s2, 4
    j       .Lvm_next

.Lop_const_builtin:
    lbu     t0, 0(s1)
    addi    s1, s1, 1
    slli    t0, t0, 8
    ori     t0, t0, ITTY_VAL_BUILTIN_TAG
    bgeu    s2, s4, .Lvm_oom
    sw      t0, 0(s2)
    addi    s2, s2, 4
    j       .Lvm_next

.Lop_make_closure:
    bgeu    s2, s4, .Lvm_oom
    lbu     t0, 0(s1)
    lbu     t1, 1(s1)
    addi    s1, s1, 2
    slli    t1, t1, 8
    or      s11, t0, t1             /* fn_id */

    sw      s2, ITTY_GC_OFF_VSTACK_PTR(s0)
    sw      s3, ITTY_GC_OFF_CSTACK_PTR(s0)
    mv      a0, s0
    li      a1, ITTY_HDR_CLOSURE_2W
    li      a2, ITTY_CLO_SIZE
    call    itty_alloc_obj
    bnez    a1, .Lvm_fatal_a1

    lw      t0, VM_OFF_CUR_ENV(s0)  /* reload fresh env after possible GC */
    sw      t0, ITTY_CLO_OFF_ENV(a0)
    slli    t1, s11, 1
    sw      t1, ITTY_CLO_OFF_FNID(a0)
    sw      a0, 0(s2)
    addi    s2, s2, 4
    j       .Lvm_next

.Lop_init_local:
    lbu     t0, 0(s1)
    addi    s1, s1, 1
    addi    s2, s2, -4
    lw      t1, 0(s2)
    lw      t2, VM_OFF_CUR_ENV(s0)
    slli    t0, t0, 2
    add     t2, t2, t0
    sw      t1, ITTY_ENV_OFF_SLOTS(t2)
    j       .Lvm_next

.Lop_get_local:
    lbu     t0, 0(s1)
    addi    s1, s1, 1
    lw      t1, VM_OFF_CUR_ENV(s0)
    slli    t0, t0, 2
    add     t1, t1, t0
    lw      t2, ITTY_ENV_OFF_SLOTS(t1)
    li      t3, ITTY_VAL_UNINIT
    beq     t2, t3, .Lvm_err_name
    bgeu    s2, s4, .Lvm_oom
    sw      t2, 0(s2)
    addi    s2, s2, 4
    j       .Lvm_next

.Lop_set_local:
    lbu     t0, 0(s1)
    addi    s1, s1, 1
    lw      t1, VM_OFF_CUR_ENV(s0)
    slli    t0, t0, 2
    add     t1, t1, t0
    lw      t2, ITTY_ENV_OFF_SLOTS(t1)
    li      t3, ITTY_VAL_UNINIT
    beq     t2, t3, .Lvm_err_name
    addi    s2, s2, -4
    lw      t2, 0(s2)
    sw      t2, ITTY_ENV_OFF_SLOTS(t1)
    j       .Lvm_next

.Lop_get_upval:
    lbu     t0, 0(s1)               /* depth */
    lbu     t1, 1(s1)               /* slot */
    addi    s1, s1, 2
    lw      t2, VM_OFF_CUR_ENV(s0)
.Lgu_walk:
    lw      t2, ITTY_ENV_OFF_PARENT(t2)
    addi    t0, t0, -1
    bnez    t0, .Lgu_walk
    slli    t1, t1, 2
    add     t2, t2, t1
    lw      t3, ITTY_ENV_OFF_SLOTS(t2)
    li      t4, ITTY_VAL_UNINIT
    beq     t3, t4, .Lvm_err_name
    bgeu    s2, s4, .Lvm_oom
    sw      t3, 0(s2)
    addi    s2, s2, 4
    j       .Lvm_next

.Lop_set_upval:
    lbu     t0, 0(s1)               /* depth */
    lbu     t1, 1(s1)               /* slot */
    addi    s1, s1, 2
    lw      t2, VM_OFF_CUR_ENV(s0)
.Lsu_walk:
    lw      t2, ITTY_ENV_OFF_PARENT(t2)
    addi    t0, t0, -1
    bnez    t0, .Lsu_walk
    slli    t1, t1, 2
    add     t2, t2, t1
    lw      t3, ITTY_ENV_OFF_SLOTS(t2)
    li      t4, ITTY_VAL_UNINIT
    beq     t3, t4, .Lvm_err_name
    addi    s2, s2, -4
    lw      t3, 0(s2)
    sw      t3, ITTY_ENV_OFF_SLOTS(t2)
    j       .Lvm_next

.Lop_get_mod:
    lbu     t0, 0(s1)               /* post_idx */
    lbu     t1, 1(s1)               /* slot */
    addi    s1, s1, 2
    slli    t0, t0, 2
    addi    t2, s0, VM_OFF_MOD_ENVS
    add     t2, t2, t0
    lw      t2, 0(t2)               /* target mod_env */
    slli    t1, t1, 2
    add     t2, t2, t1
    lw      t3, ITTY_ENV_OFF_SLOTS(t2)
    li      t4, ITTY_VAL_UNINIT
    beq     t3, t4, .Lvm_err_name
    bgeu    s2, s4, .Lvm_oom
    sw      t3, 0(s2)
    addi    s2, s2, 4
    j       .Lvm_next

.Lop_push_env:
    lbu     a2, 0(s1)               /* n_slots */
    addi    s1, s1, 1
    sw      s2, ITTY_GC_OFF_VSTACK_PTR(s0)
    sw      s3, ITTY_GC_OFF_CSTACK_PTR(s0)
    mv      a0, s0
    call    _vm_alloc_env
    bnez    a1, .Lvm_fatal_a1
    lw      t0, VM_OFF_CUR_ENV(s0)
    sw      t0, ITTY_ENV_OFF_PARENT(a0)
    sw      a0, VM_OFF_CUR_ENV(s0)
    j       .Lvm_next

.Lop_jmp:
    lbu     t0, 0(s1)
    lb      t1, 1(s1)
    addi    s1, s1, 2
    slli    t1, t1, 8
    or      t0, t0, t1
    add     s1, s1, t0
    bgez    t0, .Lvm_next
    /* Backward jump -> periodic yield */
    lw      t2, VM_OFF_YIELD_CNT(s0)
    addi    t2, t2, -1
    bgtz    t2, .Ljmp_no_y
    li      t2, VM_YIELD_INTERVAL
    sw      t2, VM_OFF_YIELD_CNT(s0)
    lw      t3, VM_OFF_HOST_OPS(s0)
    lw      t4, ITTY_HOST_OFF_YIELD(t3)
    beqz    t4, .Lvm_next
    lw      a0, VM_OFF_HOST_CTX(s0)
    jalr    ra, t4, 0
    j       .Lvm_next
.Ljmp_no_y:
    sw      t2, VM_OFF_YIELD_CNT(s0)
    j       .Lvm_next

.Lop_jmp_if_false:
    lbu     t0, 0(s1)
    lb      t1, 1(s1)
    addi    s1, s1, 2
    slli    t1, t1, 8
    or      t0, t0, t1
    addi    s2, s2, -4
    lw      t2, 0(s2)
    andi    t3, t2, 1
    bnez    t3, .Lvm_err_type       /* condition must be integer */
    bnez    t2, .Lvm_next
    add     s1, s1, t0
    j       .Lvm_next

.Lop_call:
    lbu     s11, 0(s1)              /* s11 = argc */
    addi    s1, s1, 1

    /* Sync stacks before GC-capable call */
    sw      s2, ITTY_GC_OFF_VSTACK_PTR(s0)
    sw      s3, ITTY_GC_OFF_CSTACK_PTR(s0)

    slli    t0, s11, 2
    sub     t1, s2, t0              /* t1 = args_ptr */
    lw      t2, -4(t1)              /* t2 = callee */

    /* Check Builtin immediate */
    andi    t3, t2, ITTY_IMM_TAG_MASK
    li      t4, ITTY_VAL_BUILTIN_TAG
    beq     t3, t4, .Lcall_builtin

    /* Check Closure heap object */
    andi    t3, t2, ITTY_TAG_MASK
    li      t4, ITTY_TAG_OBJ
    bne     t3, t4, .Lvm_err_type
    lw      t3, ITTY_OBJ_OFF_HDR(t2)
    andi    t3, t3, ITTY_HDR_TYPE_MASK
    li      t4, ITTY_HDR_CLOSURE
    bne     t3, t4, .Lvm_err_type

    /* User Closure call */
    lw      t3, ITTY_CLO_OFF_FNID(t2)
    srli    t3, t3, 1               /* fn_id */
    slli    t3, t3, 3               /* * ITBC_FN_SIZE (8) */
    lw      t4, VM_OFF_FNS_BASE(s0)
    add     t4, t4, t3              /* &FnMeta */
    lhu     t5, ITBC_FN_OFF_PARAM_COUNT(t4)
    bne     s11, t5, .Lvm_err_call  /* wrong arity */
    bgeu    s3, s5, .Lvm_oom        /* cstack overflow */

    lhu     t6, ITBC_FN_OFF_VAR_COUNT(t4)
    add     a2, t5, t6              /* total_slots = params + body vars */
    mv      a0, s0
    call    _vm_alloc_env
    bnez    a1, .Lvm_fatal_a1

    /* Reload callee & args_ptr from rooted vstack (GC may have moved them!) */
    slli    t0, s11, 2
    sub     t1, s2, t0              /* args_ptr */
    lw      t2, -4(t1)              /* fresh callee Closure */
    lw      t3, ITTY_CLO_OFF_ENV(t2)
    sw      t3, ITTY_ENV_OFF_PARENT(a0)

    /* Copy args[0..argc-1] into new_env.slot[0..argc-1] */
    beqz    s11, .Lcall_push_frame
    mv      t3, t1                  /* src */
    addi    t4, a0, ITTY_ENV_OFF_SLOTS /* dst */
    add     t5, t3, t0              /* src_end */
.Lcall_acpy:
    lw      t6, 0(t3)
    sw      t6, 0(t4)
    addi    t3, t3, 4
    addi    t4, t4, 4
    bltu    t3, t5, .Lcall_acpy

.Lcall_push_frame:
    /* Pop callee + args from vstack */
    addi    s2, t1, -4

    /* Push { saved_ip, saved_env } onto cstack */
    sw      s1, ITTY_CFRAME_OFF_IP(s3)
    lw      t3, VM_OFF_CUR_ENV(s0)
    sw      t3, ITTY_CFRAME_OFF_ENV(s3)
    addi    s3, s3, ITTY_CFRAME_SIZE

    /* Activate new_env & jump to FnMeta.entry_ip */
    sw      a0, VM_OFF_CUR_ENV(s0)
    lw      t3, ITTY_CLO_OFF_FNID(t2)
    srli    t3, t3, 1
    slli    t3, t3, 3
    lw      t4, VM_OFF_FNS_BASE(s0)
    add     t4, t4, t3
    lw      t5, ITBC_FN_OFF_ENTRY_IP(t4)
    lw      t6, VM_OFF_CODE_BASE(s0)
    add     s1, t6, t5
    j       .Lvm_next

.Lcall_builtin:
    srli    a1, t2, 8               /* bi_id */
    mv      a0, s0                  /* vm */
    mv      a2, t1                  /* args_ptr */
    mv      a3, s11                 /* argc */
    call    itty_call_builtin
    bnez    a1, .Lvm_fatal_a1
    /* Pop callee + argc args and push result a0 */
    slli    t0, s11, 2
    sub     s2, s2, t0
    sw      a0, -4(s2)              /* overwrites callee slot! */
    j       .Lvm_next

.Lop_unop:
    lbu     a1, 0(s1)               /* bi_id */
    addi    s1, s1, 1
    sw      s2, ITTY_GC_OFF_VSTACK_PTR(s0)
    sw      s3, ITTY_GC_OFF_CSTACK_PTR(s0)
    mv      a0, s0
    addi    a2, s2, -4              /* args_ptr = &top */
    li      a3, 1                   /* argc = 1 */
    call    itty_call_builtin
    bnez    a1, .Lvm_fatal_a1
    sw      a0, -4(s2)
    j       .Lvm_next

.Lop_binop:
    lbu     a1, 0(s1)               /* bi_id */
    addi    s1, s1, 1
    sw      s2, ITTY_GC_OFF_VSTACK_PTR(s0)
    sw      s3, ITTY_GC_OFF_CSTACK_PTR(s0)
    mv      a0, s0
    addi    a2, s2, -8              /* args_ptr = &top-1 */
    li      a3, 2                   /* argc = 2 */
    call    itty_call_builtin
    bnez    a1, .Lvm_fatal_a1
    addi    s2, s2, -4
    sw      a0, -4(s2)
    j       .Lvm_next

.Lop_index_get:
    lw      t0, -8(s2)              /* container */
    andi    t1, t0, ITTY_TAG_MASK
    li      t2, ITTY_TAG_OBJ
    bne     t1, t2, .Lvm_err_type
    lw      t0, ITTY_OBJ_OFF_HDR(t0)
    andi    t0, t0, ITTY_HDR_TYPE_MASK
    li      t1, ITTY_HDR_VEC; li a1, ITTY_BI_VGET; beq t0, t1, .Lig_call
    li      t1, ITTY_HDR_STR; li a1, ITTY_BI_SGET; beq t0, t1, .Lig_call
    li      t1, ITTY_HDR_MAP; li a1, ITTY_BI_MGET; beq t0, t1, .Lig_call
    j       .Lvm_err_type
.Lig_call:
    sw      s2, ITTY_GC_OFF_VSTACK_PTR(s0)
    sw      s3, ITTY_GC_OFF_CSTACK_PTR(s0)
    mv      a0, s0
    addi    a2, s2, -8              /* args_ptr = &container */
    li      a3, 2                   /* argc = 2 */
    call    itty_call_builtin
    bnez    a1, .Lvm_fatal_a1
    addi    s2, s2, -4
    sw      a0, -4(s2)
    j       .Lvm_next

.Lop_index_set:
    lw      t0, -12(s2)             /* container */
    andi    t1, t0, ITTY_TAG_MASK
    li      t2, ITTY_TAG_OBJ
    bne     t1, t2, .Lvm_err_type
    lw      t0, ITTY_OBJ_OFF_HDR(t0)
    andi    t0, t0, ITTY_HDR_TYPE_MASK
    li      t1, ITTY_HDR_VEC; li a1, ITTY_BI_VSET; beq t0, t1, .Lis_call
    li      t1, ITTY_HDR_STR; li a1, ITTY_BI_SSET; beq t0, t1, .Lis_call
    li      t1, ITTY_HDR_MAP; li a1, ITTY_BI_MSET; beq t0, t1, .Lis_call
    j       .Lvm_err_type
.Lis_call:
    sw      s2, ITTY_GC_OFF_VSTACK_PTR(s0)
    sw      s3, ITTY_GC_OFF_CSTACK_PTR(s0)
    mv      a0, s0
    addi    a2, s2, -12             /* args_ptr = &container */
    li      a3, 3                   /* argc = 3 */
    call    itty_call_builtin
    bnez    a1, .Lvm_fatal_a1
    addi    s2, s2, -12             /* pop container, key, val */
    j       .Lvm_next

.Lop_get_field:
    lbu     t0, 0(s1)
    lbu     t1, 1(s1)
    addi    s1, s1, 2
    slli    t1, t1, 8
    or      t0, t0, t1
    slli    t0, t0, 3               /* * ITBC_STR_SIZE (8) */
    lw      t1, VM_OFF_CSTRS_BASE(s0)
    add     t1, t1, t0
    lw      a1, ITBC_STR_OFF_DATA_OFF(t1)
    lw      t2, VM_OFF_BLOB_BASE(s0)
    add     a1, a1, t2              /* str_ptr */
    lw      a2, ITBC_STR_OFF_LEN(t1) /* str_len */
    lw      a0, -4(s2)              /* map_val */
    andi    t2, a0, ITTY_TAG_MASK
    li      t3, ITTY_TAG_OBJ
    bne     t2, t3, .Lvm_err_type
    lw      t2, ITTY_OBJ_OFF_HDR(a0)
    andi    t2, t2, ITTY_HDR_TYPE_MASK
    li      t3, ITTY_HDR_MAP
    bne     t2, t3, .Lvm_err_type
    call    itty_map_get_raw_str
    beqz    a1, .Lvm_err_domain
    sw      a0, -4(s2)
    j       .Lvm_next

.Lop_set_field:
    lbu     t0, 0(s1)
    lbu     t1, 1(s1)
    addi    s1, s1, 2
    slli    t1, t1, 8
    or      t0, t0, t1
    slli    t0, t0, 3               /* * ITBC_STR_SIZE (8) */
    lw      t1, VM_OFF_CSTRS_BASE(s0)
    add     t1, t1, t0
    lw      a2, ITBC_STR_OFF_DATA_OFF(t1)
    lw      t2, VM_OFF_BLOB_BASE(s0)
    add     a2, a2, t2              /* str_ptr */
    lw      a3, ITBC_STR_OFF_LEN(t1) /* str_len */
    lw      a1, -8(s2)              /* map_val */
    lw      a4, -4(s2)              /* val */
    andi    t2, a1, ITTY_TAG_MASK
    li      t3, ITTY_TAG_OBJ
    bne     t2, t3, .Lvm_err_type
    lw      t2, ITTY_OBJ_OFF_HDR(a1)
    andi    t2, t2, ITTY_HDR_TYPE_MASK
    li      t3, ITTY_HDR_MAP
    bne     t2, t3, .Lvm_err_type
    sw      s2, ITTY_GC_OFF_VSTACK_PTR(s0)
    sw      s3, ITTY_GC_OFF_CSTACK_PTR(s0)
    mv      a0, s0
    call    itty_map_set_raw_str
    bnez    a1, .Lvm_fatal_a1
    addi    s2, s2, -8              /* pop map, val */
    j       .Lvm_next

/* --- Normal & Error Exits --- */
.Lvm_done_ok:
    mv      a0, s0
    li      a1, ITTY_ERR_OK
    j       itty_vm_unwind

.Lvm_err_name:
    li      a1, ITTY_ERR_NAME
    j       .Lvm_fatal_a1
.Lvm_err_type:
    li      a1, ITTY_ERR_TYPE
    j       .Lvm_fatal_a1
.Lvm_err_call:
    li      a1, ITTY_ERR_CALL
    j       .Lvm_fatal_a1
.Lvm_err_domain:
    li      a1, ITTY_ERR_DOMAIN
    j       .Lvm_fatal_a1
.Lvm_oom:
    li      a1, ITTY_ERR_RESOURCE
.Lvm_fatal_a1:
    mv      s11, a1                 /* preserve error code */
    lw      t0, VM_OFF_HOST_OPS(s0)
    lw      s10, ITTY_HOST_OFF_WRITE_ERROR(t0)
    beqz    s10, .Lvm_fatal_unwind
    lw      a0, VM_OFF_HOST_CTX(s0)
    la      a1, _vm_str_err_pfx
    jalr    ra, s10, 0
    mv      a0, s11
    call    itty_err_name
    beqz    a0, .Lvm_fatal_nl
    mv      a1, a0
    lw      a0, VM_OFF_HOST_CTX(s0)
    jalr    ra, s10, 0
.Lvm_fatal_nl:
    lw      a0, VM_OFF_HOST_CTX(s0)
    la      a1, _vm_str_nl
    jalr    ra, s10, 0
.Lvm_fatal_unwind:
    mv      a0, s0
    mv      a1, s11
    j       itty_vm_unwind

.Lvm_bad_load:
    li      a0, ITTY_ERR_LOAD
    ret
.Lvm_early_oom:
    li      a0, ITTY_ERR_RESOURCE
    ret
.size itty_vm_run, . - itty_vm_run

.section .rodata.itty_vm_jtab, "a", @progbits
_vm_str_err_pfx:    .asciz "ERROR: "
_vm_str_nl:         .asciz "\n"
.balign 4
_vm_op_jtab:
    .word .Lop_nop                  /* 0x00 OP_NOP */
    .word .Lop_pop                  /* 0x01 OP_POP */
    .word .Lop_pop_env              /* 0x02 OP_POP_ENV */
    .word .Lop_ret                  /* 0x03 OP_RET */
    .word .Lop_falloff              /* 0x04 OP_FALLOFF */
    .word .Lop_halt_mod             /* 0x05 OP_HALT_MOD */
    .word .Lop_const_i8             /* 0x06 OP_CONST_I8 */
    .word .Lop_const_int            /* 0x07 OP_CONST_INT */
    .word .Lop_const_str            /* 0x08 OP_CONST_STR */
    .word .Lop_const_builtin        /* 0x09 OP_CONST_BUILTIN */
    .word .Lop_make_closure         /* 0x0A OP_MAKE_CLOSURE */
    .word .Lop_init_local           /* 0x0B OP_INIT_LOCAL */
    .word .Lop_get_local            /* 0x0C OP_GET_LOCAL */
    .word .Lop_set_local            /* 0x0D OP_SET_LOCAL */
    .word .Lop_get_upval            /* 0x0E OP_GET_UPVAL */
    .word .Lop_set_upval            /* 0x0F OP_SET_UPVAL */
    .word .Lop_get_mod              /* 0x10 OP_GET_MOD */
    .word .Lop_push_env             /* 0x11 OP_PUSH_ENV */
    .word .Lop_jmp                  /* 0x12 OP_JMP */
    .word .Lop_jmp_if_false         /* 0x13 OP_JMP_IF_FALSE */
    .word .Lop_call                 /* 0x14 OP_CALL */
    .word .Lop_unop                 /* 0x15 OP_UNOP */
    .word .Lop_binop                /* 0x16 OP_BINOP */
    .word .Lop_index_get            /* 0x17 OP_INDEX_GET */
    .word .Lop_index_set            /* 0x18 OP_INDEX_SET */
    .word .Lop_get_field            /* 0x19 OP_GET_FIELD */
    .word .Lop_set_field            /* 0x1A OP_SET_FIELD */
