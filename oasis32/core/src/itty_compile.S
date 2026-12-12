/*
 * ============================================================================
 * Itty Compiler — DFS Module Loader, Phase 2 Resolver & `itty_compile`
 * ============================================================================
 * Public entry point:
 *   itty_compile(a0 = host_ops, a1 = host_ctx, a2 = entry_abs_path,
 *                a3 = out_buf, a4 = out_cap, a5 = scratch_buf, a6 = scratch_cap)
 *     -> (a0 = itbc_blob_size, a1 = ITTY_ERR_OK | ITTY_ERR_*)
 *
 * Reference: oasis32/README.md §2, §5.2–§5.4, core/include/itty_comp.h
 * ============================================================================
 */

#include "itty_comp.h"
#include "path.h"

.section .text.itty_compile, "ax", @progbits

/* ----------------------------------------------------------------------------
 * _bytes_eq(a0 = p1, a1 = len1, a2 = p2, a3 = len2) -> a0 = 1 if equal else 0
 * ---------------------------------------------------------------------------- */
.type   _bytes_eq, @function
_bytes_eq:
    bne     a1, a3, .Lbe_no
    add     t0, a0, a1
.Lbe_loop:
    bgeu    a0, t0, .Lbe_yes
    lbu     t1, 0(a0)
    lbu     t2, 0(a2)
    bne     t1, t2, .Lbe_no
    addi    a0, a0, 1
    addi    a2, a2, 1
    j       .Lbe_loop
.Lbe_yes:
    li      a0, 1
    ret
.Lbe_no:
    li      a0, 0
    ret
.size _bytes_eq, . - _bytes_eq

/* ----------------------------------------------------------------------------
 * _parent_dir(a0 = abs_path_cstr, a1 = dst_buf)
 *   Copies directory prefix of canonical absolute path into `dst_buf`.
 *   E.g. "/sub/main.ity" -> "/sub", "/main.ity" -> "/".
 * ---------------------------------------------------------------------------- */
.type   _parent_dir, @function
_parent_dir:
    mv      t0, a0                  /* scan */
    mv      t1, a0                  /* last_slash = start */
    li      t2, PATH_SEP
.Lpd_scan:
    lbu     t3, 0(t0)
    beqz    t3, .Lpd_copy
    bne     t3, t2, .Lpd_next
    mv      t1, t0
.Lpd_next:
    addi    t0, t0, 1
    j       .Lpd_scan
.Lpd_copy:
    bne     t1, a0, .Lpd_loop
    /* Last slash is at index 0 -> "/" */
    sb      t2, 0(a1)
    sb      zero, 1(a1)
    ret
.Lpd_loop:
    bgeu    a0, t1, .Lpd_end
    lbu     t3, 0(a0)
    sb      t3, 0(a1)
    addi    a0, a0, 1
    addi    a1, a1, 1
    j       .Lpd_loop
.Lpd_end:
    sb      zero, 0(a1)
    ret
.size _parent_dir, . - _parent_dir


/* ----------------------------------------------------------------------------
 * _load_module(a0 = comp, a1 = abs_path_cstr) -> (a0 = mod_idx, a1 = err)
 *   DFS module loader with cycle detection (ERR_LOAD), single shared source
 *   buffer (released before recursing into imports), and post-order tracking.
 * ---------------------------------------------------------------------------- */
.type   _load_module, @function
_load_module:
    /* 560 B frame: 256B parent_dir at 0(sp), 256B resolved at 256(sp), regs at 512..559 */
    addi    sp, sp, -560
    sw      ra, 556(sp)
    sw      s0, 552(sp)
    sw      s1, 548(sp)
    sw      s2, 544(sp)
    sw      s3, 540(sp)
    sw      s4, 536(sp)
    sw      s5, 532(sp)

    mv      s0, a0                  /* comp */
    mv      s1, a1                  /* abs_path_cstr */

    /* 1. Check if abs_path_cstr already in mods[0..num_mods-1] */
    lw      s2, COMP_OFF_NUM_MODS(s0)
    li      s3, 0
.Llm_find:
    bgeu    s3, s2, .Llm_new
    lw      t0, COMP_OFF_MODS(s0)
    li      t1, CMOD_SIZE
    mul     t1, s3, t1
    add     s4, t0, t1              /* &mods[s3] */
    lw      a0, CMOD_OFF_PATH_PTR(s4)
    mv      a1, s1
    call    str_eq
    bnez    a0, .Llm_found
    addi    s3, s3, 1
    j       .Llm_find

.Llm_found:
    lhu     t0, CMOD_OFF_STATE(s4)
    li      t1, MOD_STATE_VISITING
    beq     t0, t1, .Llm_err_load   /* import cycle! */
    mv      a0, s3
    li      a1, ITTY_ERR_OK
    j       .Llm_ret

.Llm_new:
    /* Check limits: num_mods < COMP_MAX_MODS, import_depth < COMP_MAX_IMPORT_DEPTH */
    li      t0, COMP_MAX_MODS
    bgeu    s2, t0, .Llm_err_res
    lw      t0, COMP_OFF_IMPORT_DEPTH(s0)
    li      t1, COMP_MAX_IMPORT_DEPTH
    bgeu    t0, t1, .Llm_err_res
    addi    t0, t0, 1
    sw      t0, COMP_OFF_IMPORT_DEPTH(s0)

    /* Copy abs_path_cstr into scratch pool */
    mv      a0, s1
    call    str_len
    addi    s3, a0, 1               /* path_buf_size = len + 1 */
    mv      a0, s0
    mv      a1, s3
    call    comp_scratch_alloc
    beqz    a0, .Llm_err_res_dec
    mv      s5, a0                  /* saved path ptr */
    mv      a1, s1
    mv      a2, s3
    call    str_copy                /* str_copy(dst=a0, src=a1, dst_size=a2) */

    /* Init mods[s2] as VISITING */
    lw      t0, COMP_OFF_MODS(s0)
    li      t1, CMOD_SIZE
    mul     t1, s2, t1
    add     s4, t0, t1              /* s4 = &mods[s2] */
    sw      s5, CMOD_OFF_PATH_PTR(s4)
    li      t0, MOD_STATE_VISITING
    sh      t0, CMOD_OFF_STATE(s4)
    li      t0, COMP_NONE
    sh      t0, CMOD_OFF_IMP_HEAD(s4)
    sh      t0, CMOD_OFF_IMP_TAIL(s4)
    sh      zero, CMOD_OFF_VAR_COUNT(s4)

    addi    t0, s2, 1
    sw      t0, COMP_OFF_NUM_MODS(s0)

    /* Read source file into shared src_buf via host_ops->read_file */
    lw      t0, COMP_OFF_HOST_OPS(s0)
    lw      t1, ITTY_HOST_OFF_READ_FILE(t0)
    lw      a0, COMP_OFF_HOST_CTX(s0)
    mv      a1, s5
    lw      a2, COMP_OFF_SRC_BUF(s0)
    lw      a3, COMP_OFF_SRC_BUF_CAP(s0)
    jalr    ra, t1, 0
    bltz    a0, .Llm_read_err

    /* Lex & parse module (src_buf is free again as soon as this returns!) */
    mv      a3, a0                  /* src_len */
    mv      a0, s0
    mv      a1, s2                  /* mod_idx */
    lw      a2, COMP_OFF_SRC_BUF(s0)
    call    comp_parse_module
    bnez    a0, .Llm_err_a0_dec

    /* Compute importer's parent directory once into 0(sp) */
    mv      a0, s5
    mv      a1, sp
    call    _parent_dir

    /* Walk mods[s2]'s imports in order */
    lhu     s3, CMOD_OFF_IMP_HEAD(s4)
.Llm_imp_loop:
    li      t0, COMP_NONE
    beq     s3, t0, .Llm_finish

    lw      t0, COMP_OFF_IMPS(s0)
    slli    t1, s3, 4               /* * CIMP_SIZE (16) */
    add     s5, t0, t1              /* s5 = &imps[s3] */

    lw      t2, CIMP_OFF_RAW_PATH_PTR(s5)
    lw      t3, CIMP_OFF_RAW_PATH_LEN(s5)

    /* Reject embedded NUL byte in import path -> ERR_LOAD */
    mv      t4, t2
    add     t5, t2, t3
.Llm_nul_chk:
    bgeu    t4, t5, .Llm_nul_ok
    lbu     t6, 0(t4)
    beqz    t6, .Llm_err_load_dec
    addi    t4, t4, 1
    j       .Llm_nul_chk
.Llm_nul_ok:

    /* Check built-in language modules: "sys" and "val" */
    mv      a0, t2
    mv      a1, t3
    la      a2, _str_sys
    li      a3, 3
    call    _bytes_eq
    bnez    a0, .Llm_imp_sys

    lw      a0, CIMP_OFF_RAW_PATH_PTR(s5)
    lw      a1, CIMP_OFF_RAW_PATH_LEN(s5)
    la      a2, _str_val
    li      a3, 3
    call    _bytes_eq
    bnez    a0, .Llm_imp_val

    /* User module: resolve path via lib/path:path_resolve into 256(sp) */
    mv      a0, sp                  /* base_abs = parent_dir */
    lw      a1, CIMP_OFF_RAW_PATH_PTR(s5)
    addi    a2, sp, 256             /* dst_buf */
    li      a3, PATH_BUF_SIZE       /* 256 */
    call    path_resolve
    bltz    a0, .Llm_err_load_dec

    /* Recurse DFS on resolved path */
    mv      a0, s0
    addi    a1, sp, 256
    call    _load_module
    bnez    a1, .Llm_err_a1_dec

    li      t0, IMP_KIND_USER
    sh      t0, CIMP_OFF_TARGET_KIND(s5)
    sh      a0, CIMP_OFF_TARGET_ID(s5)
    j       .Llm_imp_next

.Llm_imp_sys:
    li      t0, IMP_KIND_SYS
    sh      t0, CIMP_OFF_TARGET_KIND(s5)
    j       .Llm_imp_next

.Llm_imp_val:
    li      t0, IMP_KIND_VAL
    sh      t0, CIMP_OFF_TARGET_KIND(s5)

.Llm_imp_next:
    lhu     s3, CIMP_OFF_NEXT(s5)
    j       .Llm_imp_loop

.Llm_finish:
    /* Mark VISITED, assign post_idx, append to post_order[] */
    li      t0, MOD_STATE_VISITED
    sh      t0, CMOD_OFF_STATE(s4)
    lw      t1, COMP_OFF_NUM_POST(s0)
    sh      t1, CMOD_OFF_POST_IDX(s4)
    lw      t2, COMP_OFF_POST_ORDER(s0)
    slli    t3, t1, 1
    add     t2, t2, t3
    sh      s2, 0(t2)
    addi    t1, t1, 1
    sw      t1, COMP_OFF_NUM_POST(s0)

    lw      t0, COMP_OFF_IMPORT_DEPTH(s0)
    addi    t0, t0, -1
    sw      t0, COMP_OFF_IMPORT_DEPTH(s0)

    mv      a0, s2
    li      a1, ITTY_ERR_OK
    j       .Llm_ret

.Llm_read_err:
    li      t0, -2
    beq     a0, t0, .Llm_err_res_dec
.Llm_err_load_dec:
    li      a0, ITTY_ERR_LOAD
.Llm_err_a0_dec:
    mv      a1, a0
.Llm_err_a1_dec:
    lw      t0, COMP_OFF_IMPORT_DEPTH(s0)
    addi    t0, t0, -1
    sw      t0, COMP_OFF_IMPORT_DEPTH(s0)
    li      a0, 0
    j       .Llm_ret

.Llm_err_res_dec:
    li      a1, ITTY_ERR_RESOURCE
    j       .Llm_err_a1_dec
.Llm_err_load:
    li      a0, 0
    li      a1, ITTY_ERR_LOAD
    j       .Llm_ret
.Llm_err_res:
    li      a0, 0
    li      a1, ITTY_ERR_RESOURCE

.Llm_ret:
    lw      s5, 532(sp)
    lw      s4, 536(sp)
    lw      s3, 540(sp)
    lw      s2, 544(sp)
    lw      s1, 548(sp)
    lw      s0, 552(sp)
    lw      ra, 556(sp)
    addi    sp, sp, 560
    ret
.size _load_module, . - _load_module


/* ----------------------------------------------------------------------------
 * _match_import(a0 = comp, a1 = mod_idx, a2 = sym_id)
 *   -> (a0 = IMP_KIND_* or -1, a1 = target_post_idx, a2 = slot_or_bi_id)
 *   Searches direct imports of `mod_idx` in order (first match wins).
 * ---------------------------------------------------------------------------- */
.type   _match_import, @function
_match_import:
    addi    sp, sp, -48
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)
    sw      s3, 28(sp)
    sw      s4, 24(sp)
    sw      s5, 20(sp)
    sw      s6, 16(sp)

    mv      s0, a0                  /* comp */
    /* Load target sym (ptr in s1, len in s2) */
    lw      t0, COMP_OFF_SYMS(s0)
    slli    t1, a2, 3
    add     t0, t0, t1
    lw      s1, SYM_OFF_PTR(t0)
    lhu     s2, SYM_OFF_LEN(t0)

    /* Head of mod_idx's imp list */
    lw      t0, COMP_OFF_MODS(s0)
    li      t1, CMOD_SIZE
    mul     t1, a1, t1
    add     t0, t0, t1
    lhu     s3, CMOD_OFF_IMP_HEAD(t0)

.Lmi_loop:
    li      t0, COMP_NONE
    beq     s3, t0, .Lmi_none

    lw      t0, COMP_OFF_IMPS(s0)
    slli    t1, s3, 4
    add     s4, t0, t1              /* s4 = &imps[s3] */

    /* Apply optional prefix match */
    mv      s5, s1                  /* orig_ptr */
    mv      s6, s2                  /* orig_len */
    lhu     t0, CIMP_OFF_PREFIX_SYM(s4)
    li      t1, COMP_NONE
    beq     t0, t1, .Lmi_priv_chk

    lw      t2, COMP_OFF_SYMS(s0)
    slli    t3, t0, 3
    add     t2, t2, t3
    lw      t3, SYM_OFF_PTR(t2)     /* pfx_ptr */
    lhu     t4, SYM_OFF_LEN(t2)     /* pfx_len */
    bleu    s2, t4, .Lmi_next       /* must have at least 1 char after prefix */

    mv      a0, s1
    mv      a1, t4
    mv      a2, t3
    mv      a3, t4
    call    _bytes_eq
    beqz    a0, .Lmi_next

    add     s5, s1, t4              /* stripped orig_ptr */
    sub     s6, s2, t4              /* stripped orig_len */

.Lmi_priv_chk:
    /* Private symbols starting with '_' are never exported */
    beqz    s6, .Lmi_next
    lbu     t0, 0(s5)
    li      t1, '_'
    beq     t0, t1, .Lmi_next

    lhu     t0, CIMP_OFF_TARGET_KIND(s4)
    beqz    t0, .Lmi_user

    /* Stdlib ("sys" or "val") */
    mv      a0, t0
    mv      a1, s5
    mv      a2, s6
    call    comp_lookup_stdlib
    bltz    a0, .Lmi_next
    mv      a2, a0                  /* bi_id */
    lhu     a0, CIMP_OFF_TARGET_KIND(s4)
    li      a1, 0
    j       .Lmi_ret

.Lmi_user:
    /* Search target user module's root_scope vars */
    lhu     t0, CIMP_OFF_TARGET_ID(s4)
    lw      t1, COMP_OFF_MODS(s0)
    li      t2, CMOD_SIZE
    mul     t2, t0, t2
    add     t1, t1, t2              /* &target_mod */
    lhu     t2, CMOD_OFF_ROOT_SCOPE(t1)
    lw      t3, COMP_OFF_SCOPES(s0)
    li      t4, CSCOPE_SIZE
    mul     t4, t2, t4
    add     t3, t3, t4
    lhu     t4, CSCOPE_OFF_VAR_HEAD(t3)

.Lmi_uvar_loop:
    li      t5, COMP_NONE
    beq     t4, t5, .Lmi_next
    lw      t5, COMP_OFF_VARS(s0)
    slli    t6, t4, 3
    add     t5, t5, t6              /* &vars[t4] */
    lhu     a0, CVAR_OFF_SYM_ID(t5)
    lw      a2, COMP_OFF_SYMS(s0)
    slli    a0, a0, 3
    add     a2, a2, a0
    lw      a0, SYM_OFF_PTR(a2)
    lhu     a1, SYM_OFF_LEN(a2)
    mv      a2, s5
    mv      a3, s6
    /* Save t1, t4, t5 across leaf _bytes_eq? _bytes_eq only clobbers t0-t2! */
    /* Move t1 (&target_mod) into a4 (untouched by _bytes_eq) */
    mv      a4, t1
    call    _bytes_eq
    mv      t1, a4
    bnez    a0, .Lmi_uhit
    lhu     t4, CVAR_OFF_NEXT(t5)
    j       .Lmi_uvar_loop

.Lmi_uhit:
    li      a0, IMP_KIND_USER
    lhu     a1, CMOD_OFF_POST_IDX(t1)
    lhu     a2, CVAR_OFF_SLOT_IDX(t5)
    j       .Lmi_ret

.Lmi_next:
    lhu     s3, CIMP_OFF_NEXT(s4)
    j       .Lmi_loop

.Lmi_none:
    li      a0, -1
    li      a1, 0
    li      a2, 0

.Lmi_ret:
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
.size _match_import, . - _match_import


/* ----------------------------------------------------------------------------
 * _resolve_all(a0 = comp) -> a0 = ITTY_ERR_OK | ERR_NAME | ERR_CALL | ERR_RESOURCE
 * ---------------------------------------------------------------------------- */
.type   _resolve_all, @function
_resolve_all:
    addi    sp, sp, -48
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)
    sw      s3, 28(sp)
    sw      s4, 24(sp)
    sw      s5, 20(sp)

    mv      s0, a0

    /* 1. Report any deferred semantic error from Phase 1 */
    lw      a0, COMP_OFF_DEFERRED_ERR(s0)
    bnez    a0, .Lra_ret

    /* 2. Check module-scope var vs. direct-import collisions */
    lw      s1, COMP_OFF_NUM_MODS(s0)
    li      s2, 0
.Lra_mod_loop:
    bgeu    s2, s1, .Lra_fixups
    lw      t0, COMP_OFF_MODS(s0)
    li      t1, CMOD_SIZE
    mul     t1, s2, t1
    add     t0, t0, t1
    lhu     t2, CMOD_OFF_ROOT_SCOPE(t0)
    lw      t3, COMP_OFF_SCOPES(s0)
    li      t4, CSCOPE_SIZE
    mul     t4, t2, t4
    add     t3, t3, t4
    lhu     s3, CSCOPE_OFF_VAR_HEAD(t3)

.Lra_mvar_loop:
    li      t0, COMP_NONE
    beq     s3, t0, .Lra_mod_next
    lw      t0, COMP_OFF_VARS(s0)
    slli    t1, s3, 3
    add     s4, t0, t1
    mv      a0, s0
    mv      a1, s2
    lhu     a2, CVAR_OFF_SYM_ID(s4)
    call    _match_import
    bgez    a0, .Lra_err_name       /* module var collides with imported name! */
    lhu     s3, CVAR_OFF_NEXT(s4)
    j       .Lra_mvar_loop

.Lra_mod_next:
    addi    s2, s2, 1
    j       .Lra_mod_loop

    /* 3. Resolve & patch every fixup in-place */
.Lra_fixups:
    lw      s1, COMP_OFF_NUM_FIXUPS(s0)
    li      s2, 0
.Lra_fix_loop:
    bgeu    s2, s1, .Lra_ok

    lw      t0, COMP_OFF_FIXUPS(s0)
    li      t1, CFIX_SIZE
    mul     t1, s2, t1
    add     s3, t0, t1              /* s3 = &fixups[s2] */

    lhu     s4, CFIX_OFF_SCOPE_ID(s3)
    lhu     s5, CFIX_OFF_SYM_ID(s3)
    li      t2, 0                   /* depth */

    /* Walk lexical scope chain outward */
.Lra_sc_walk:
    lw      t0, COMP_OFF_SCOPES(s0)
    li      t1, CSCOPE_SIZE
    mul     t1, s4, t1
    add     t0, t0, t1              /* &scopes[s4] */
    lhu     t3, CSCOPE_OFF_VAR_HEAD(t0)

.Lra_sv_walk:
    li      t4, COMP_NONE
    beq     t3, t4, .Lra_sc_parent
    lw      t4, COMP_OFF_VARS(s0)
    slli    t5, t3, 3
    add     t4, t4, t5
    lhu     t5, CVAR_OFF_SYM_ID(t4)
    beq     t5, s5, .Lra_found_lex
    lhu     t3, CVAR_OFF_NEXT(t4)
    j       .Lra_sv_walk

.Lra_sc_parent:
    lhu     t3, CSCOPE_OFF_PARENT(t0)
    li      t4, COMP_NONE
    beq     t3, t4, .Lra_try_imp
    /* Only count a runtime Env hop if the scope we are leaving has_env (bit 1) */
    lhu     t5, CSCOPE_OFF_IS_FUN(t0)
    andi    t5, t5, 2
    beqz    t5, .Lra_sc_no_hop
    addi    t2, t2, 1
.Lra_sc_no_hop:
    mv      s4, t3
    j       .Lra_sc_walk

.Lra_found_lex:
    lhu     t5, CVAR_OFF_SLOT_IDX(t4)
    lw      t6, CFIX_OFF_BC_OFF(s3)
    lw      a0, COMP_OFF_CODE_BUF(s0)
    add     t6, a0, t6              /* patch ptr */
    lbu     a1, CFIX_OFF_IS_ASSIGN(s3)
    bnez    t2, .Lra_patch_upval

    /* Local (depth == 0) */
    li      a2, OP_GET_LOCAL
    beqz    a1, .Lra_pl_emit
    li      a2, OP_SET_LOCAL
.Lra_pl_emit:
    sb      a2, 0(t6)
    sb      t5, 1(t6)
    sb      zero, 2(t6)             /* OP_NOP */
    j       .Lra_fix_next

.Lra_patch_upval:
    li      a2, 255
    bgtu    t2, a2, .Lra_err_res
    li      a2, OP_GET_UPVAL
    beqz    a1, .Lra_pu_emit
    li      a2, OP_SET_UPVAL
.Lra_pu_emit:
    sb      a2, 0(t6)
    sb      t2, 1(t6)               /* depth */
    sb      t5, 2(t6)               /* slot */
    j       .Lra_fix_next

.Lra_try_imp:
    /* Not in lexical scopes -> search owning module's direct imports */
    lhu     a1, CSCOPE_OFF_MOD_IDX(t0)
    mv      a0, s0
    mv      a2, s5
    call    _match_import
    bltz    a0, .Lra_err_name       /* undeclared identifier */

    lbu     t0, CFIX_OFF_IS_ASSIGN(s3)
    bnez    t0, .Lra_err_name       /* read-only imported binding */

    lw      t1, CFIX_OFF_BC_OFF(s3)
    lw      t2, COMP_OFF_CODE_BUF(s0)
    add     t1, t2, t1
    beqz    a0, .Lra_patch_mod

    /* Stdlib builtin */
    li      t0, OP_CONST_BUILTIN
    sb      t0, 0(t1)
    sb      a2, 1(t1)               /* bi_id */
    sb      zero, 2(t1)             /* OP_NOP */
    j       .Lra_fix_next

.Lra_patch_mod:
    li      t0, OP_GET_MOD
    sb      t0, 0(t1)
    sb      a1, 1(t1)               /* target post_idx */
    sb      a2, 2(t1)               /* target slot_idx */

.Lra_fix_next:
    addi    s2, s2, 1
    j       .Lra_fix_loop

.Lra_ok:
    li      a0, ITTY_ERR_OK
    j       .Lra_ret
.Lra_err_name:
    li      a0, ITTY_ERR_NAME
    j       .Lra_ret
.Lra_err_res:
    li      a0, ITTY_ERR_RESOURCE
.Lra_ret:
    lw      s5, 20(sp)
    lw      s4, 24(sp)
    lw      s3, 28(sp)
    lw      s2, 32(sp)
    lw      s1, 36(sp)
    lw      s0, 40(sp)
    lw      ra, 44(sp)
    addi    sp, sp, 48
    ret
.size _resolve_all, . - _resolve_all


/* ----------------------------------------------------------------------------
 * Public: itty_compile(a0 = host_ops, a1 = host_ctx, a2 = entry_abs_path,
 *                      a3 = out_buf, a4 = out_cap,
 *                      a5 = scratch_buf, a6 = scratch_cap)
 *   -> (a0 = itbc_blob_size, a1 = ITTY_ERR_OK | ITTY_ERR_*)
 * ---------------------------------------------------------------------------- */
.global itty_compile
.type   itty_compile, @function
itty_compile:
    addi    sp, sp, -48
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)

    /* Align scratch_buf up to 4 bytes and verify space for CompCtx */
    add     t1, a5, a6              /* scratch_end */
    addi    s0, a5, 3
    andi    s0, s0, -4              /* comp = aligned scratch_buf */
    sub     t2, t1, s0
    li      t3, COMP_CTX_SIZE
    bltu    t2, t3, .Lic_oom

    /* Zero CompCtx */
    mv      t0, s0
    add     t3, s0, t3
.Lic_zero:
    sw      zero, 0(t0)
    addi    t0, t0, 4
    bltu    t0, t3, .Lic_zero

    sw      a0, COMP_OFF_HOST_OPS(s0)
    sw      a1, COMP_OFF_HOST_CTX(s0)
    sw      a3, COMP_OFF_OUT_BUF(s0)
    sw      a4, COMP_OFF_OUT_CAP(s0)
    sw      t3, COMP_OFF_SCRATCH_CUR(s0)
    sw      t1, COMP_OFF_SCRATCH_END(s0)
    mv      s1, a2                  /* entry_abs_path */

    /* Carve fixed compiler tables from scratch_buf */
    mv a0, s0; li a1, (COMP_SYM_BUCKETS * 2); call comp_scratch_alloc; beqz a0, .Lic_oom
    sw a0, COMP_OFF_SYM_BUCKETS(s0)
    /* Fill sym_buckets with COMP_NONE (0xFFFF) */
    li t0, -1; mv t1, a0; addi t2, a0, (COMP_SYM_BUCKETS * 2)
.Lic_init_bkt:
    sw t0, 0(t1); addi t1, t1, 4; bltu t1, t2, .Lic_init_bkt

    mv a0, s0; li a1, (COMP_MAX_SYMS * SYM_SIZE);      call comp_scratch_alloc; beqz a0, .Lic_oom; sw a0, COMP_OFF_SYMS(s0)
    mv a0, s0; li a1, (COMP_MAX_MODS * CMOD_SIZE);     call comp_scratch_alloc; beqz a0, .Lic_oom; sw a0, COMP_OFF_MODS(s0)
    mv a0, s0; li a1, (COMP_MAX_MODS * 2);             call comp_scratch_alloc; beqz a0, .Lic_oom; sw a0, COMP_OFF_POST_ORDER(s0)
    mv a0, s0; li a1, (COMP_MAX_IMPS * CIMP_SIZE);     call comp_scratch_alloc; beqz a0, .Lic_oom; sw a0, COMP_OFF_IMPS(s0)
    mv a0, s0; li a1, (COMP_MAX_SCOPES * CSCOPE_SIZE); call comp_scratch_alloc; beqz a0, .Lic_oom; sw a0, COMP_OFF_SCOPES(s0)
    mv a0, s0; li a1, (COMP_MAX_VARS * CVAR_SIZE);     call comp_scratch_alloc; beqz a0, .Lic_oom; sw a0, COMP_OFF_VARS(s0)
    mv a0, s0; li a1, (COMP_MAX_FIXUPS * CFIX_SIZE);   call comp_scratch_alloc; beqz a0, .Lic_oom; sw a0, COMP_OFF_FIXUPS(s0)
    mv a0, s0; li a1, (COMP_MAX_FNS * ITBC_FN_SIZE);   call comp_scratch_alloc; beqz a0, .Lic_oom; sw a0, COMP_OFF_FNS(s0)
    mv a0, s0; li a1, (COMP_MAX_CINTS * 4);            call comp_scratch_alloc; beqz a0, .Lic_oom; sw a0, COMP_OFF_CINTS(s0)
    mv a0, s0; li a1, (COMP_MAX_CSTRS * ITBC_STR_SIZE);call comp_scratch_alloc; beqz a0, .Lic_oom; sw a0, COMP_OFF_CSTRS(s0)
    mv a0, s0; li a1, COMP_STR_DECODE_CAP;             call comp_scratch_alloc; beqz a0, .Lic_oom; sw a0, COMP_OFF_STR_DECODE_BUF(s0)

    /* Partition remaining scratch into: 1/4 str_data, 1/4 code_buf, 1/4 src_buf, 1/4 sym/path pool */
    lw      t0, COMP_OFF_SCRATCH_CUR(s0)
    lw      t1, COMP_OFF_SCRATCH_END(s0)
    sub     t2, t1, t0
    srli    s2, t2, 2               /* quarter = remaining / 4 */
    andi    s2, s2, -4
    li      t3, 256
    bltu    s2, t3, .Lic_oom

    mv a0, s0; mv a1, s2; call comp_scratch_alloc; beqz a0, .Lic_oom
    sw a0, COMP_OFF_STR_DATA(s0); sw s2, COMP_OFF_STR_DATA_CAP(s0)

    mv a0, s0; mv a1, s2; call comp_scratch_alloc; beqz a0, .Lic_oom
    sw a0, COMP_OFF_CODE_BUF(s0); sw s2, COMP_OFF_CODE_CAP(s0)

    mv a0, s0; mv a1, s2; call comp_scratch_alloc; beqz a0, .Lic_oom
    sw a0, COMP_OFF_SRC_BUF(s0); sw s2, COMP_OFF_SRC_BUF_CAP(s0)

    /* Phase 1: DFS load, lex, parse, emit */
    mv      a0, s0
    mv      a1, s1
    call    _load_module
    bnez    a1, .Lic_err_a1

    /* Phase 2: Static name resolution & validation */
    mv      a0, s0
    call    _resolve_all
    bnez    a0, .Lic_err_a0

    /* Serialize final "ITBC" bytecode blob into out_buf */
    mv      a0, s0
    call    comp_serialize_itbc
    j       .Lic_ret

.Lic_oom:
    li      a0, 0
    li      a1, ITTY_ERR_RESOURCE
    j       .Lic_ret
.Lic_err_a0:
    mv      a1, a0
.Lic_err_a1:
    li      a0, 0
.Lic_ret:
    lw      s2, 32(sp)
    lw      s1, 36(sp)
    lw      s0, 40(sp)
    lw      ra, 44(sp)
    addi    sp, sp, 48
    ret
.size itty_compile, . - itty_compile

.section .rodata.itty_compile, "a", @progbits
_str_sys:       .ascii "sys"
_str_val:       .ascii "val"
