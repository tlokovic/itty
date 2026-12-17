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


/* ----------------------------------------------------------------------------
 * itty_vm_mod_state(a0 = vm, a1 = mod_id) -> a0 = state_ptr or 0
 *   Pure leaf lookup into VmModTable for PIC `.imod` per-module state.
 * ---------------------------------------------------------------------------- */
.section .text.itty_vm_mod_state, "ax", @progbits
.global itty_vm_mod_state
.type   itty_vm_mod_state, @function
itty_vm_mod_state:
    lw      t0, VM_OFF_MOD_TABLE(a0)
    beqz    t0, .Lvms_zero
    lw      t1, VM_MODTBL_OFF_MAX_ID(t0)
    bgtu    a1, t1, .Lvms_zero
    slli    t2, a1, 3
    add     t0, t0, t2
    lw      a0, (VM_MODTBL_OFF_ENTRIES + VM_MODTBL_ENTRY_OFF_STATE)(t0)
    ret
.Lvms_zero:
    li      a0, 0
    ret
.size itty_vm_mod_state, . - itty_vm_mod_state


/* ----------------------------------------------------------------------------
 * Read-Only VM Callback Table (`itty_vm_api_table`) for PIC `.imod` Modules
 * ---------------------------------------------------------------------------- */
.section .rodata.itty_vm_api, "a", @progbits
.balign 4
.global itty_vm_api_table
itty_vm_api_table:
    .word   itty_str_new                /* VM_API_OFF_STR_NEW (0x00) */
    .word   itty_str_reserve            /* VM_API_OFF_STR_RESERVE (0x04) */
    .word   itty_vec_new                /* VM_API_OFF_VEC_NEW (0x08) */
    .word   itty_vec_push               /* VM_API_OFF_VEC_PUSH (0x0C) */
    .word   itty_vec_clear              /* VM_API_OFF_VEC_CLEAR (0x10) */
    .word   itty_map_new                /* VM_API_OFF_MAP_NEW (0x14) */
    .word   itty_map_set_raw_str        /* VM_API_OFF_MAP_SET_RAW_STR (0x18) */
    .word   itty_gc_collect             /* VM_API_OFF_GC_COLLECT (0x1C) */
    .word   itty_vm_mod_state           /* VM_API_OFF_MOD_STATE (0x20) */
.size itty_vm_api_table, . - itty_vm_api_table

.section .text.itty_vm_run, "ax", @progbits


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

    /* Align ram_base up to 16 bytes; load any bundled .imod modules first */
    add     t1, a5, a6              /* ram_end */
    addi    t0, a5, 15
    andi    t0, t0, -16

    /* Save caller regs on stack if we need to call itty_vm_load_imods */
    lw      t2, ITBC_HDR_OFF_NUM_EXT_MODS(a2)
    li      t5, 0                   /* t5 = mod_table (0 if none) */
    beqz    t2, .Lvm_no_imods

    addi    sp, sp, -48
    sw      ra, 44(sp)
    sw      a0, 40(sp)
    sw      a1, 36(sp)
    sw      a2, 32(sp)
    sw      a3, 28(sp)
    sw      a4, 24(sp)
    sw      t1, 20(sp)

    mv      a0, a2                  /* itbc_blob */
    mv      a1, t0                  /* ram_base */
    mv      a2, t1                  /* ram_end */
    call    itty_vm_load_imods      /* -> (a0=mod_tbl, a1=new_ram_base, a2=err) */
    mv      t5, a0
    mv      t0, a1
    mv      t6, a2

    lw      t1, 20(sp)
    lw      a4, 24(sp)
    lw      a3, 28(sp)
    lw      a2, 32(sp)
    lw      a1, 36(sp)
    lw      a0, 40(sp)
    lw      ra, 44(sp)
    addi    sp, sp, 48

    beqz    t6, .Lvm_no_imods
    mv      a0, t6
    ret

.Lvm_no_imods:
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
    addi    t6, s0, VM_CTX_SIZE
.Lvm_zroots:
    sw      zero, 0(t4)
    addi    t4, t4, 4
    bltu    t4, t6, .Lvm_zroots

    sw      a0, VM_OFF_HOST_OPS(s0)
    sw      a1, VM_OFF_HOST_CTX(s0)
    sw      a2, VM_OFF_BLOB_BASE(s0)
    la      t4, itty_vm_api_table
    sw      t4, VM_OFF_API_TABLE(s0)
    sw      t5, VM_OFF_MOD_TABLE(s0)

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

    /* Initialize any loaded PIC `.imod` modules (calls init_off(vm, state)) */
    mv      a0, s0
    call    itty_vm_init_imods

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
    slli    t0, s10, 4              /* * ITBC_MOD_SIZE (16) */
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

    slli    t0, s10, 4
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

.Lop_pop_envs:
    lbu     t0, 0(s1)
    addi    s1, s1, 1
    beqz    t0, .Lvm_next
    lw      t1, VM_OFF_CUR_ENV(s0)
.Lpe_loop:
    lw      t1, ITTY_ENV_OFF_PARENT(t1)
    addi    t0, t0, -1
    bnez    t0, .Lpe_loop
    sw      t1, VM_OFF_CUR_ENV(s0)
    j       .Lvm_next

.Lop_ret:
    addi    s2, s2, -4
    lw      t0, 0(s2)               /* return value */
    j       .Lop_ret_val

.Lop_ret_null:
    li      t0, ITTY_VAL_NULL
.Lop_ret_val:
    addi    s3, s3, -ITTY_CFRAME_SIZE
    lw      s1, ITTY_CFRAME_OFF_IP(s3)
    lw      t1, ITTY_CFRAME_OFF_ENV(s3)
    lw      s2, ITTY_CFRAME_OFF_VSP(s3)
    sw      t1, VM_OFF_CUR_ENV(s0)
    sw      t0, 0(s2)
    addi    s2, s2, 4
    j       .Lvm_next

.Lop_halt_mod:
    addi    s10, s10, 1
    j       .Lvm_mod_run

.Lop_const_false:
    li      t0, ITTY_VAL_FALSE
    j       .Lop_push_imm
.Lop_const_true:
    li      t0, ITTY_VAL_TRUE
    j       .Lop_push_imm
.Lop_const_null:
    li      t0, ITTY_VAL_NULL
.Lop_push_imm:
    bgeu    s2, s4, .Lvm_oom
    sw      t0, 0(s2)
    addi    s2, s2, 4
    j       .Lvm_next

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

.Lop_const_ext:
    lbu     t0, 0(s1)               /* mod_id */
    lbu     t1, 1(s1)               /* fn_idx */
    addi    s1, s1, 2
    slli    t0, t0, 16
    slli    t1, t1, 8
    or      t0, t0, t1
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
    li      t3, ITTY_VAL_TRUE
    beq     t2, t3, .Lvm_next
    li      t3, ITTY_VAL_FALSE
    bne     t2, t3, .Lvm_err_type   /* condition must be boolean */
    add     s1, s1, t0
    j       .Lvm_next

.Lop_jmp_if_true:
    lbu     t0, 0(s1)
    lb      t1, 1(s1)
    addi    s1, s1, 2
    slli    t1, t1, 8
    or      t0, t0, t1
    addi    s2, s2, -4
    lw      t2, 0(s2)
    li      t3, ITTY_VAL_FALSE
    beq     t2, t3, .Lvm_next
    li      t3, ITTY_VAL_TRUE
    bne     t2, t3, .Lvm_err_type   /* condition must be boolean */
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

    /* Push { saved_ip, saved_env, saved_vsp } onto cstack */
    sw      s1, ITTY_CFRAME_OFF_IP(s3)
    lw      t3, VM_OFF_CUR_ENV(s0)
    sw      t3, ITTY_CFRAME_OFF_ENV(s3)
    sw      s2, ITTY_CFRAME_OFF_VSP(s3)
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

.Lop_for_range_init:
    lbu     t0, 0(s1)
    lb      t1, 1(s1)
    addi    s1, s1, 2
    slli    t1, t1, 8
    or      t0, t0, t1              /* t0 = exit_rel */
    lw      t2, -12(s2)             /* cur */
    lw      t3, -8(s2)              /* end */
    lw      t4, -4(s2)              /* step */
    or      t5, t2, t3
    or      t5, t5, t4
    andi    t5, t5, 1
    bnez    t5, .Lvm_err_type       /* all 3 must be ints */
    beqz    t4, .Lvm_err_domain     /* step == 0 -> ERR_DOMAIN */
    bltz    t4, .Lfri_neg
    bge     t2, t3, .Lfri_exit      /* step > 0: exit if cur >= end */
    j       .Lfri_go
.Lfri_neg:
    ble     t2, t3, .Lfri_exit      /* step < 0: exit if cur <= end */
.Lfri_go:
    bgeu    s2, s4, .Lvm_oom
    sw      t2, 0(s2)               /* push initial cur for OP_INIT_LOCAL 0 */
    addi    s2, s2, 4
    j       .Lvm_next
.Lfri_exit:
    add     s1, s1, t0
    j       .Lvm_next

.Lop_for_range_step:
    lbu     t0, 0(s1)
    lb      t1, 1(s1)
    addi    s1, s1, 2
    slli    t1, t1, 8
    or      t0, t0, t1              /* t0 = top_rel (negative) */
    lw      t2, -12(s2)             /* cur_fix */
    lw      t3, -8(s2)              /* end_fix */
    lw      t4, -4(s2)              /* step_fix */
    srai    t2, t2, 1               /* cur_raw */
    srai    t3, t3, 1               /* end_raw */
    srai    t4, t4, 1               /* step_raw */
    add     t2, t2, t4              /* next_raw (32-bit signed: never overflows!) */
    bltz    t4, .Lfrs_neg
    bge     t2, t3, .Lvm_next       /* done -> fall through to break_cleanup */
    j       .Lfrs_cont
.Lfrs_neg:
    ble     t2, t3, .Lvm_next       /* done -> fall through to break_cleanup */
.Lfrs_cont:
    slli    t2, t2, 1               /* valid 31-bit tagged fixnum */
    sw      t2, -12(s2)             /* update cur */
    bgeu    s2, s4, .Lvm_oom
    sw      t2, 0(s2)               /* push cur for OP_INIT_LOCAL 0 */
    addi    s2, s2, 4
    add     s1, s1, t0              /* jump back to loop_top */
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

.Lop_for_iter_next:
    lbu     t6, 0(s1)               /* t6 = two_vars (0 or 1) */
    lbu     t0, 1(s1)
    lb      t1, 2(s1)
    addi    s1, s1, 3
    slli    t1, t1, 8
    or      s11, t0, t1             /* s11 = exit_rel */

    /* Sync stacks before GC-capable Map key copy or Closure/Builtin call */
    sw      s2, ITTY_GC_OFF_VSTACK_PTR(s0)
    sw      s3, ITTY_GC_OFF_CSTACK_PTR(s0)

    lw      t2, -8(s2)              /* t2 = iter_obj */
    lw      t3, -4(s2)              /* t3 = cursor_fix */
    srai    t3, t3, 1               /* t3 = cursor_raw */

    /* Builtin generator? */
    andi    t4, t2, ITTY_IMM_TAG_MASK
    li      t5, ITTY_VAL_BUILTIN_TAG
    beq     t4, t5, .Lfin_builtin

    /* Must be Heap Object */
    andi    t4, t2, ITTY_TAG_MASK
    li      t5, ITTY_TAG_OBJ
    bne     t4, t5, .Lvm_err_type
    lw      t4, ITTY_OBJ_OFF_HDR(t2)
    andi    t4, t4, ITTY_HDR_TYPE_MASK
    li      t5, ITTY_HDR_VEC
    beq     t4, t5, .Lfin_vec
    li      t5, ITTY_HDR_STR
    beq     t4, t5, .Lfin_str
    li      t5, ITTY_HDR_MAP
    beq     t4, t5, .Lfin_map
    li      t5, ITTY_HDR_CLOSURE
    beq     t4, t5, .Lfin_closure
    j       .Lvm_err_type

.Lfin_vec:
    lw      t4, ITTY_VEC_OFF_LEN(t2)
    srli    t4, t4, 1               /* len */
    bgeu    t3, t4, .Lfin_exit
    lw      t5, ITTY_VEC_OFF_BUF(t2)
    addi    t5, t5, ITTY_VALBUF_OFF_DATA
    slli    t0, t3, 2
    add     t5, t5, t0
    lw      t0, 0(t5)               /* elem */
    addi    t1, t3, 1
    slli    t1, t1, 1
    sw      t1, -4(s2)              /* cursor = idx + 1 */
    beqz    t6, .Lfin_push1_skip3
    /* 2-var: push idx_fix, elem */
    addi    t4, s2, 8
    bgtu    t4, s4, .Lvm_oom
    slli    t3, t3, 1
    sw      t3, 0(s2)
    sw      t0, 4(s2)
    addi    s2, s2, 8
    j       .Lvm_next

.Lfin_str:
    lw      t4, ITTY_STR_OFF_LEN(t2)
    srli    t4, t4, 1               /* len */
    bgeu    t3, t4, .Lfin_exit
    lw      t5, ITTY_STR_OFF_BUF(t2)
    addi    t5, t5, ITTY_RAWBUF_OFF_DATA
    add     t5, t5, t3
    lbu     t0, 0(t5)
    slli    t0, t0, 1               /* byte_fix */
    addi    t1, t3, 1
    slli    t1, t1, 1
    sw      t1, -4(s2)              /* cursor = idx + 1 */
    beqz    t6, .Lfin_push1_skip3
    addi    t4, s2, 8
    bgtu    t4, s4, .Lvm_oom
    slli    t3, t3, 1
    sw      t3, 0(s2)
    sw      t0, 4(s2)
    addi    s2, s2, 8
    j       .Lvm_next

.Lfin_map:
    lw      t4, ITTY_MAP_OFF_LEN(t2)
    beqz    t4, .Lfin_exit
    lw      t5, ITTY_MAP_OFF_BUF(t2)
    lw      t4, ITTY_OBJ_OFF_HDR(t5)
    srli    t4, t4, (ITTY_HDR_CNT_SHIFT + 1) /* cap_entries = words / 2 */
    addi    t5, t5, ITTY_VALBUF_OFF_DATA
    li      a3, ITTY_VAL_UNINIT
.Lfin_map_scan:
    bgeu    t3, t4, .Lfin_exit
    slli    t0, t3, 3               /* slot * 8 */
    add     t1, t5, t0
    lw      a4, 0(t1)               /* key */
    bne     a4, a3, .Lfin_map_hit
    addi    t3, t3, 1
    j       .Lfin_map_scan
.Lfin_map_hit:
    lw      t0, 4(t1)               /* val */
    addi    t1, t3, 1
    slli    t1, t1, 1
    sw      t1, -4(s2)              /* cursor = slot + 1 */
    beqz    t6, .Lfin_push1_skip3
    /* 2-var: if key is Str, clone a fresh copy (GC-safe!) */
    andi    t4, a4, 1
    beqz    t4, .Lfin_map_push2     /* int key: no copy needed */
    lw      t4, ITTY_OBJ_OFF_HDR(a4)
    andi    t4, t4, ITTY_HDR_TYPE_MASK
    li      t5, ITTY_HDR_STR
    bne     t4, t5, .Lfin_map_push2 /* vec/map key: return reference directly */
    lw      a1, ITTY_STR_OFF_LEN(a4)
    srli    a1, a1, 1               /* byte len */
    mv      a0, s0
    li      a2, 0
    call    itty_str_new
    bnez    a1, .Lvm_fatal_a1
    /* Reload map & slot from rooted vstack after possible GC */
    lw      t2, -8(s2)              /* fresh map */
    lw      t3, -4(s2)
    srai    t3, t3, 1
    addi    t3, t3, -1              /* slot */
    lw      t5, ITTY_MAP_OFF_BUF(t2)
    addi    t5, t5, ITTY_VALBUF_OFF_DATA
    slli    t0, t3, 3
    add     t5, t5, t0
    lw      a4, 0(t5)               /* orig Str key */
    lw      t0, 4(t5)               /* fresh val */
    lw      t1, ITTY_STR_OFF_LEN(a4)
    srli    t1, t1, 1               /* byte len */
    beqz    t1, .Lfin_map_str_done
    lw      t2, ITTY_STR_OFF_BUF(a4)
    addi    t2, t2, ITTY_RAWBUF_OFF_DATA /* src */
    lw      t3, ITTY_STR_OFF_BUF(a0)
    addi    t3, t3, ITTY_RAWBUF_OFF_DATA /* dst */
    add     t4, t2, t1
.Lfin_map_scpy:
    lbu     t5, 0(t2)
    sb      t5, 0(t3)
    addi    t2, t2, 1
    addi    t3, t3, 1
    bltu    t2, t4, .Lfin_map_scpy
.Lfin_map_str_done:
    mv      a4, a0                  /* cloned Str key */
.Lfin_map_push2:
    addi    t4, s2, 8
    bgtu    t4, s4, .Lvm_oom
    sw      a4, 0(s2)
    sw      t0, 4(s2)
    addi    s2, s2, 8
    j       .Lvm_next

.Lfin_builtin:
    bnez    t6, .Lvm_err_type       /* 2-var on generator -> ERR_TYPE */
    srli    a1, t2, 8               /* bi_id */
    mv      a0, s0
    mv      a2, s2                  /* args_ptr */
    li      a3, 0                   /* argc = 0 */
    call    itty_call_builtin
    bnez    a1, .Lvm_fatal_a1
    li      t1, ITTY_VAL_NULL
    beq     a0, t1, .Lfin_exit
    mv      t0, a0
    j       .Lfin_push1_skip3

.Lfin_closure:
    bnez    t6, .Lvm_err_type       /* 2-var on generator -> ERR_TYPE */
    bgeu    s2, s4, .Lvm_oom        /* ensure vstack room for return value */
    lw      t3, ITTY_CLO_OFF_FNID(t2)
    srli    t3, t3, 1
    slli    t3, t3, 3
    lw      t4, VM_OFF_FNS_BASE(s0)
    add     t4, t4, t3              /* &FnMeta */
    lhu     t5, ITBC_FN_OFF_PARAM_COUNT(t4)
    bnez    t5, .Lvm_err_call       /* generator must be 0-arg */
    bgeu    s3, s5, .Lvm_oom        /* cstack overflow */
    lhu     a2, ITBC_FN_OFF_VAR_COUNT(t4)
    mv      a0, s0
    call    _vm_alloc_env
    bnez    a1, .Lvm_fatal_a1
    lw      t2, -8(s2)              /* reload Closure after possible GC */
    lw      t3, ITTY_CLO_OFF_ENV(t2)
    sw      t3, ITTY_ENV_OFF_PARENT(a0)
    /* Push CallFrame with saved_ip = s1 (points at OP_FOR_GEN_CHECK) and saved_vsp = s2 */
    sw      s1, ITTY_CFRAME_OFF_IP(s3)
    lw      t3, VM_OFF_CUR_ENV(s0)
    sw      t3, ITTY_CFRAME_OFF_ENV(s3)
    sw      s2, ITTY_CFRAME_OFF_VSP(s3)
    addi    s3, s3, ITTY_CFRAME_SIZE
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

.Lfin_push1_skip3:
    bgeu    s2, s4, .Lvm_oom
    sw      t0, 0(s2)
    addi    s2, s2, 4
    addi    s1, s1, 3               /* skip 3-byte OP_FOR_GEN_CHECK */
    j       .Lvm_next

.Lfin_exit:
    add     s1, s1, s11
    j       .Lvm_next

.Lop_for_gen_check:
    lbu     t0, 0(s1)
    lb      t1, 1(s1)
    addi    s1, s1, 2
    slli    t1, t1, 8
    or      t0, t0, t1              /* t0 = exit_rel */
    lw      t2, -4(s2)              /* generator return value */
    li      t3, ITTY_VAL_NULL
    bne     t2, t3, .Lvm_next       /* non-null -> keep on vstack for OP_INIT_LOCAL 0 */
    addi    s2, s2, -4              /* pop null */
    add     s1, s1, t0              /* jump to break_cleanup */
    j       .Lvm_next

.Lop_alloc_env:
    bgeu    s2, s4, .Lvm_oom
    lbu     a2, 0(s1)               /* n_slots */
    addi    s1, s1, 1
    sw      s2, ITTY_GC_OFF_VSTACK_PTR(s0)
    sw      s3, ITTY_GC_OFF_CSTACK_PTR(s0)
    mv      a0, s0
    call    _vm_alloc_env
    bnez    a1, .Lvm_fatal_a1
    lw      t0, VM_OFF_CUR_ENV(s0)
    sw      t0, ITTY_ENV_OFF_PARENT(a0)
    sw      a0, 0(s2)               /* park Env on vstack */
    addi    s2, s2, 4
    j       .Lvm_next

.Lop_enter_env:
    lw      t0, -4(s2)              /* peek parked Env */
    sw      t0, VM_OFF_CUR_ENV(s0)
    j       .Lop_reset_env_t0

.Lop_reset_env:
    lw      t0, VM_OFF_CUR_ENV(s0)
.Lop_reset_env_t0:
    lw      t1, ITTY_OBJ_OFF_HDR(t0)
    srli    t1, t1, ITTY_HDR_CNT_SHIFT  /* total words = 1 (parent) + n_slots */
    addi    t1, t1, -1                  /* n_slots */
    beqz    t1, .Lvm_next
    addi    t2, t0, ITTY_ENV_OFF_SLOTS
    slli    t1, t1, 2
    add     t3, t2, t1
    li      t4, ITTY_VAL_UNINIT
.Lre_loop:
    sw      t4, 0(t2)
    addi    t2, t2, 4
    bltu    t2, t3, .Lre_loop
    j       .Lvm_next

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
    mv      s9, a0                  /* preserve args_ptr if ERR_FAIL */
    lw      t0, VM_OFF_HOST_OPS(s0)
    lw      s10, ITTY_HOST_OFF_WRITE_ERROR(t0)
    beqz    s10, .Lvm_fatal_unwind
    lw      a0, VM_OFF_HOST_CTX(s0)
    la      a1, _vm_str_err_pfx
    jalr    ra, s10, 0
    mv      a0, s11
    call    itty_err_name
    beqz    a0, .Lvm_fatal_msg
    mv      a1, a0
    lw      a0, VM_OFF_HOST_CTX(s0)
    jalr    ra, s10, 0
.Lvm_fatal_msg:
    /* For ERR_FAIL, format optional custom message args [s9, s2) */
    li      t0, ITTY_ERR_FAIL
    bne     s11, t0, .Lvm_fatal_hdr_nl
    beqz    s9, .Lvm_fatal_hdr_nl
    bgeu    s9, s2, .Lvm_fatal_hdr_nl
    mv      a0, s0
    mv      a1, s9
    mv      a2, s2
    call    _vm_print_fail_msg
.Lvm_fatal_hdr_nl:
    lw      a0, VM_OFF_HOST_CTX(s0)
    la      a1, _vm_str_nl
    jalr    ra, s10, 0
.Lvm_fatal_loc:
    /* Primary faulting location (ip - code_base - 1) on its own "  at " line */
    lw      t0, VM_OFF_CODE_BASE(s0)
    bltu    s1, t0, .Lvm_fatal_unwind
    sub     a2, s1, t0
    beqz    a2, .Lvm_fl_go
    addi    a2, a2, -1
.Lvm_fl_go:
    mv      a0, s0
    la      a1, _vm_str_bt_at
    call    _vm_print_loc
    beqz    a0, .Lvm_fatal_unwind

    /* Walk cstack top-down for call-stack backtrace (max 16 frames) */
    lw      s8, ITTY_GC_OFF_CSTACK_BASE(s0)
    mv      s9, s3                  /* cur cstack_ptr */
    li      s7, 16                  /* max frames */
.Lvm_bt_loop:
    bleu    s9, s8, .Lvm_fatal_unwind
    beqz    s7, .Lvm_bt_more
    addi    s9, s9, -ITTY_CFRAME_SIZE
    lw      t0, ITTY_CFRAME_OFF_IP(s9)
    lw      t1, VM_OFF_CODE_BASE(s0)
    sub     a2, t0, t1
    beqz    a2, .Lvm_bt_pr
    addi    a2, a2, -1
.Lvm_bt_pr:
    mv      a0, s0
    la      a1, _vm_str_bt_at
    call    _vm_print_loc
    addi    s7, s7, -1
    j       .Lvm_bt_loop
.Lvm_bt_more:
    lw      a0, VM_OFF_HOST_CTX(s0)
    la      a1, _vm_str_bt_more
    jalr    ra, s10, 0
    j       .Lvm_fatal_unwind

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


/* ----------------------------------------------------------------------------
 * _vm_lookup_loc(a0 = vm, a1 = ip_off) -> (a0 = path_cstr_or_0, a1 = line_or_0)
 *   Leaf helper: finds owning ModMeta [entry_ip, code_end_ip) and scans the
 *   2-byte delta / 5-byte escape line table for the line covering `ip_off`.
 * ---------------------------------------------------------------------------- */
.type   _vm_lookup_loc, @function
_vm_lookup_loc:
    lw      t0, VM_OFF_BLOB_BASE(a0)
    lw      t1, ITBC_HDR_OFF_NUM_MODS(t0)
    lw      t2, ITBC_HDR_OFF_MODS_OFF(t0)
    add     t2, t0, t2              /* &ModMeta[0] */
    li      t3, 0                   /* path_cstr */
.Lvll_mod:
    beqz    t1, .Lvll_line
    lw      t4, ITBC_MOD_OFF_ENTRY_IP(t2)
    lw      t5, ITBC_MOD_OFF_CODE_END_IP(t2)
    bltu    a1, t4, .Lvll_mnext
    bgeu    a1, t5, .Lvll_mnext
    lw      t3, ITBC_MOD_OFF_PATH_OFF(t2)
    add     t3, t0, t3
    j       .Lvll_line
.Lvll_mnext:
    addi    t2, t2, ITBC_MOD_SIZE
    addi    t1, t1, -1
    j       .Lvll_mod

.Lvll_line:
    lw      t4, ITBC_HDR_OFF_LINES_LEN(t0)
    beqz    t4, .Lvll_ret_zero
    lw      t5, ITBC_HDR_OFF_LINES_OFF(t0)
    add     t5, t0, t5              /* ptr */
    add     t6, t5, t4              /* end */
    li      a2, 0                   /* cur_ip */
    li      a3, 0                   /* cur_line */
    li      a4, 0                   /* best_line */
.Lvll_scan:
    bgeu    t5, t6, .Lvll_done
    lbu     a5, 0(t5)
    li      a6, 0xFF
    beq     a5, a6, .Lvll_esc
    /* 2-byte delta: dip = a5, dline = 1(t5) */
    add     a2, a2, a5
    lbu     a6, 1(t5)
    add     a3, a3, a6
    addi    t5, t5, 2
    j       .Lvll_chk
.Lvll_esc:
    /* 5-byte absolute: ip16 at 1..2, line16 at 3..4 */
    lbu     a2, 1(t5)
    lbu     a6, 2(t5)
    slli    a6, a6, 8
    or      a2, a2, a6
    lbu     a3, 3(t5)
    lbu     a6, 4(t5)
    slli    a6, a6, 8
    or      a3, a3, a6
    addi    t5, t5, 5
.Lvll_chk:
    bgtu    a2, a1, .Lvll_done
    mv      a4, a3
    j       .Lvll_scan
.Lvll_done:
    mv      a0, t3
    mv      a1, a4
    ret
.Lvll_ret_zero:
    mv      a0, t3
    li      a1, 0
    ret
.size _vm_lookup_loc, . - _vm_lookup_loc


/* ----------------------------------------------------------------------------
 * _vm_print_loc(a0 = vm, a1 = pfx_cstr, a2 = ip_off) -> a0 = 1 if printed else 0
 *   Prints "<pfx><path>:<line>\n" via host_ops->write_error.
 * ---------------------------------------------------------------------------- */
.type   _vm_print_loc, @function
_vm_print_loc:
    addi    sp, sp, -48             /* 16B dec_buf at 0(sp), regs at 16..47 */
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)
    sw      s3, 28(sp)
    sw      s4, 24(sp)

    mv      s0, a0                  /* vm */
    mv      s1, a1                  /* pfx_cstr */
    mv      a1, a2                  /* ip_off */
    call    _vm_lookup_loc
    beqz    a0, .Lvpl_none
    mv      s2, a0                  /* path_cstr */
    mv      s3, a1                  /* line */

    lw      t0, VM_OFF_HOST_OPS(s0)
    lw      s4, ITTY_HOST_OFF_WRITE_ERROR(t0)

    lw      a0, VM_OFF_HOST_CTX(s0)
    mv      a1, s1
    jalr    ra, s4, 0
    lw      a0, VM_OFF_HOST_CTX(s0)
    mv      a1, s2
    jalr    ra, s4, 0
    beqz    s3, .Lvpl_nl
    lw      a0, VM_OFF_HOST_CTX(s0)
    la      a1, _vm_str_colon
    jalr    ra, s4, 0
    mv      a0, s3
    mv      a1, sp
    li      a2, 16
    call    str_u32_to_dec
    lw      a0, VM_OFF_HOST_CTX(s0)
    mv      a1, sp
    jalr    ra, s4, 0
.Lvpl_nl:
    lw      a0, VM_OFF_HOST_CTX(s0)
    la      a1, _vm_str_nl
    jalr    ra, s4, 0
    li      a0, 1
    j       .Lvpl_ret
.Lvpl_none:
    li      a0, 0
.Lvpl_ret:
    lw      s4, 24(sp)
    lw      s3, 28(sp)
    lw      s2, 32(sp)
    lw      s1, 36(sp)
    lw      s0, 40(sp)
    lw      ra, 44(sp)
    addi    sp, sp, 48
    ret
.size _vm_print_loc, . - _vm_print_loc


/* ----------------------------------------------------------------------------
 * _vm_print_fail_msg(a0 = vm, a1 = args_ptr, a2 = args_end)
 *   Formats `args_ptr..args_end` using `itty_fmt_val_slice` (zero heap alloc)
 *   and prints ": <msg>" via host_ops->write_error in NUL-safe 63-byte chunks.
 *   Omits ": " if all formatted slices are empty.
 * ---------------------------------------------------------------------------- */
.type   _vm_print_fail_msg, @function
_vm_print_fail_msg:
    addi    sp, sp, -112            /* 0..63: chunk buf, 64..79: tmp16, 80..111: regs */
    sw      ra, 108(sp)
    sw      s0, 104(sp)
    sw      s1, 100(sp)
    sw      s2,  96(sp)
    sw      s3,  92(sp)
    sw      s4,  88(sp)
    sw      s5,  84(sp)
    sw      s6,  80(sp)

    mv      s0, a0                  /* vm */
    mv      s1, a1                  /* cur arg ptr */
    mv      s2, a2                  /* args_end */
    lw      t0, VM_OFF_HOST_OPS(s0)
    lw      s3, ITTY_HOST_OFF_WRITE_ERROR(t0)
    li      s4, 0                   /* printed_colon = 0 */

.Lvpfm_arg:
    bgeu    s1, s2, .Lvpfm_ret
    lw      a0, 0(s1)
    addi    a1, sp, 64              /* 16B tmp buf */
    call    itty_fmt_val_slice      /* a0 = ptr, a1 = len */
    beqz    a1, .Lvpfm_next_arg

    mv      s5, a0                  /* slice cur */
    add     s6, a0, a1              /* slice end */

    bnez    s4, .Lvpfm_chunk_outer
    li      s4, 1
    lw      a0, VM_OFF_HOST_CTX(s0)
    la      a1, _vm_str_colon_sp
    jalr    ra, s3, 0

.Lvpfm_chunk_outer:
    bgeu    s5, s6, .Lvpfm_next_arg
    mv      t0, sp                  /* dst */
    addi    t1, sp, 63              /* dst_limit */
.Lvpfm_chunk:
    bgeu    s5, s6, .Lvpfm_flush
    bgeu    t0, t1, .Lvpfm_flush
    lbu     t2, 0(s5)
    addi    s5, s5, 1
    beqz    t2, .Lvpfm_chunk        /* skip interior NUL */
    sb      t2, 0(t0)
    addi    t0, t0, 1
    j       .Lvpfm_chunk
.Lvpfm_flush:
    beq     t0, sp, .Lvpfm_chunk_outer
    sb      zero, 0(t0)
    lw      a0, VM_OFF_HOST_CTX(s0)
    mv      a1, sp
    jalr    ra, s3, 0
    j       .Lvpfm_chunk_outer

.Lvpfm_next_arg:
    addi    s1, s1, 4
    j       .Lvpfm_arg

.Lvpfm_ret:
    lw      s6,  80(sp)
    lw      s5,  84(sp)
    lw      s4,  88(sp)
    lw      s3,  92(sp)
    lw      s2,  96(sp)
    lw      s1, 100(sp)
    lw      s0, 104(sp)
    lw      ra, 108(sp)
    addi    sp, sp, 112
    ret
.size _vm_print_fail_msg, . - _vm_print_fail_msg

.section .rodata.itty_vm_jtab, "a", @progbits
_vm_str_err_pfx:    .asciz "ERROR: "
_vm_str_colon_sp:   .asciz ": "
_vm_str_bt_at:      .asciz "  at "
_vm_str_bt_more:    .asciz "  ...\n"
_vm_str_colon:      .asciz ":"
_vm_str_nl:         .asciz "\n"
.balign 4
_vm_op_jtab:
    .word .Lop_nop                  /* 0x00 OP_NOP */
    .word .Lop_pop                  /* 0x01 OP_POP */
    .word .Lop_pop_env              /* 0x02 OP_POP_ENV */
    .word .Lop_ret                  /* 0x03 OP_RET */
    .word .Lop_ret_null             /* 0x04 OP_RET_NULL */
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
    .word .Lop_const_false          /* 0x1B OP_CONST_FALSE */
    .word .Lop_const_true           /* 0x1C OP_CONST_TRUE */
    .word .Lop_const_null           /* 0x1D OP_CONST_NULL */
    .word .Lop_pop_envs             /* 0x1E OP_POP_ENVS */
    .word .Lop_for_range_init       /* 0x1F OP_FOR_RANGE_INIT */
    .word .Lop_for_range_step       /* 0x20 OP_FOR_RANGE_STEP */
    .word .Lop_for_iter_next        /* 0x21 OP_FOR_ITER_NEXT */
    .word .Lop_for_gen_check        /* 0x22 OP_FOR_GEN_CHECK */
    .word .Lop_reset_env            /* 0x23 OP_RESET_ENV */
    .word .Lop_alloc_env            /* 0x24 OP_ALLOC_ENV */
    .word .Lop_enter_env            /* 0x25 OP_ENTER_ENV */
    .word .Lop_jmp_if_true          /* 0x26 OP_JMP_IF_TRUE */
    .word .Lop_const_ext            /* 0x27 OP_CONST_EXT */
