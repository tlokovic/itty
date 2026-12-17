/*
 * ============================================================================
 * Itty PIC `.imod` Loader & Dispatch Unit Tests (`itty_imod_test.S`)
 * ============================================================================
 * Embeds the real `itty_add_imod`-built `test_imod.imod` (mod_id = 250) and
 * verifies:
 *   1. `itty_vm_imods_end` on valid & corrupt `.imod` bundles
 *   2. End-to-end execution via `OP_CONST_EXT`, `VmModTable`, `init_off`,
 *      per-module `state_size` persistence, PC-relative `.rodata`, and
 *      `vm_api->str_new` GC allocation
 *   3. Error handling: bad magic (`ITTY_ERR_LOAD`), mismatched mod_id
 *      (`ITTY_ERR_LOAD`), and out-of-bounds `fn_idx` (`ITTY_ERR_CALL`)
 * ============================================================================
 */

#include "itty_vm.h"
#include "test_harness.h"

#define TEST_IMOD_ID        250
#define IMOD_TEST_ARENA_SZ  16384
#define IMOD_TEST_BLOB_SZ   2048

.section .rodata.test_imod_bin, "a", @progbits
.balign 16
_test_imod_bin_start:
    .incbin "test_imod.imod"
_test_imod_bin_end:

/* Helper: build a 1-module ITBC blob at `imod_test_blob` with bytecode at
 * (a0 = code_ptr, a1 = code_len), `num_ext_mods = 1`, `ext_mods = [250]`,
 * and append a fresh copy of `_test_imod_bin_start` at align16(itbc_size).
 * Returns a0 = imod_base inside `imod_test_blob`.
 */
.section .text._build_imod_bundle, "ax", @progbits
_build_imod_bundle:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)

    mv      s0, a0                      /* code_ptr */
    mv      s1, a1                      /* code_len */

    la      s2, imod_test_blob
    /* Layout:
     *   0x00..0x3F: ITBC header (64 B)
     *   0x40..0x4F: ModMeta[0] (16 B)
     *   0x50..    : bytecode (code_len B)
     *   ext_off   : u8[1] = { 250 }
     *   total_sz  : align4(ext_off + 1)
     */
    li      t0, ITBC_MAGIC
    sw      t0, ITBC_HDR_OFF_MAGIC(s2)
    li      t0, 1
    sw      t0, ITBC_HDR_OFF_NUM_MODS(s2)
    sw      zero, ITBC_HDR_OFF_NUM_FNS(s2)
    sw      zero, ITBC_HDR_OFF_NUM_CINTS(s2)
    sw      zero, ITBC_HDR_OFF_NUM_CSTRS(s2)
    li      t0, ITBC_HDR_SIZE           /* 0x40 */
    sw      t0, ITBC_HDR_OFF_MODS_OFF(s2)
    li      t0, (ITBC_HDR_SIZE + ITBC_MOD_SIZE) /* 0x50 */
    sw      t0, ITBC_HDR_OFF_FNS_OFF(s2)
    sw      t0, ITBC_HDR_OFF_CINTS_OFF(s2)
    sw      t0, ITBC_HDR_OFF_CSTRS_OFF(s2)
    sw      t0, ITBC_HDR_OFF_CODE_OFF(s2)
    sw      s1, ITBC_HDR_OFF_CODE_LEN(s2)

    add     t1, t0, s1                  /* lines_off = ext_mods_off = 0x50 + code_len */
    sw      t1, ITBC_HDR_OFF_LINES_OFF(s2)
    sw      zero, ITBC_HDR_OFF_LINES_LEN(s2)
    li      t2, 1
    sw      t2, ITBC_HDR_OFF_NUM_EXT_MODS(s2)
    sw      t1, ITBC_HDR_OFF_EXT_MODS_OFF(s2)

    addi    t2, t1, 1
    addi    t2, t2, 3
    andi    t2, t2, -4                  /* total_size */
    sw      t2, ITBC_HDR_OFF_TOTAL_SIZE(s2)

    /* ModMeta[0] at +0x40 */
    addi    t3, s2, ITBC_HDR_SIZE
    sw      zero, ITBC_MOD_OFF_ENTRY_IP(t3)
    sw      s1,   ITBC_MOD_OFF_CODE_END_IP(t3)
    sw      zero, ITBC_MOD_OFF_VAR_COUNT(t3)
    sw      zero, ITBC_MOD_OFF_PATH_OFF(t3)

    /* Copy bytecode to +0x50 */
    addi    t3, s2, (ITBC_HDR_SIZE + ITBC_MOD_SIZE)
    li      t4, 0
.Lbib_code:
    bgeu    t4, s1, .Lbib_ext
    add     t5, s0, t4
    lbu     t5, 0(t5)
    add     t6, t3, t4
    sb      t5, 0(t6)
    addi    t4, t4, 1
    j       .Lbib_code

.Lbib_ext:
    /* Write ext_mods[0] = TEST_IMOD_ID */
    add     t3, s2, t1
    li      t4, TEST_IMOD_ID
    sb      t4, 0(t3)

    /* Copy test_imod.imod at align16(total_size) */
    addi    t2, t2, 15
    andi    t2, t2, -16
    add     a0, s2, t2                  /* return imod_base */
    mv      t3, a0
    la      t4, _test_imod_bin_start
    la      t5, _test_imod_bin_end
.Lbib_imod:
    bgeu    t4, t5, .Lbib_done
    lw      t6, 0(t4)
    sw      t6, 0(t3)
    addi    t4, t4, 4
    addi    t3, t3, 4
    j       .Lbib_imod

.Lbib_done:
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret


/* ============================================================================
 * Public Test Entry: test_itty_imod_unit()
 * ============================================================================ */
.section .text.test_itty_imod_unit, "ax", @progbits
.global test_itty_imod_unit
.type   test_itty_imod_unit, @function
test_itty_imod_unit:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)

    /* ------------------------------------------------------------------------
     * 1. Valid bundle: init(10), add_state(5)->15, add_state(7)->22,
     *    slen(hello())->2, exit(22 + 2) -> exit code 24
     * ------------------------------------------------------------------------ */
    la      a0, _bc_imod_valid
    la      a1, _bc_imod_valid_end
    sub     a1, a1, a0
    call    _build_imod_bundle
    mv      s0, a0                      /* s0 = imod_base */

    /* Check itty_vm_imods_end succeeds and matches imod_base + total_size */
    la      a0, imod_test_blob
    la      a1, imod_test_blob
    li      t0, IMOD_TEST_BLOB_SZ
    add     a1, a1, t0
    call    itty_vm_imods_end
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_imod_end_ok
    lw      t0, IMOD_HDR_OFF_TOTAL_SIZE(s0)
    add     t0, s0, t0
    TEST_ASSERT_EQ a0, t0, lbl_imod_end_ptr

    /* Run via itty_vm_run (no host_ops needed!) */
    la      a0, _imod_test_host_ops
    li      a1, 0
    la      a2, imod_test_blob
    li      a3, 0
    li      a4, 0
    la      a5, imod_test_arena
    li      a6, IMOD_TEST_ARENA_SZ
    call    itty_vm_run
    TEST_ASSERT_EQ_IMM a0, 24, lbl_imod_run_ok

    /* ------------------------------------------------------------------------
     * 2. Corrupt IMOD magic -> itty_vm_imods_end & itty_vm_run return ERR_LOAD
     * ------------------------------------------------------------------------ */
    sw      zero, IMOD_HDR_OFF_MAGIC(s0)
    la      a0, imod_test_blob
    la      a1, imod_test_blob
    li      t0, IMOD_TEST_BLOB_SZ
    add     a1, a1, t0
    call    itty_vm_imods_end
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_LOAD, lbl_imod_bad_magic_end

    la      a0, _imod_test_host_ops
    li      a1, 0
    la      a2, imod_test_blob
    li      a3, 0
    li      a4, 0
    la      a5, imod_test_arena
    li      a6, IMOD_TEST_ARENA_SZ
    call    itty_vm_run
    TEST_ASSERT_EQ_IMM a0, ITTY_ERR_LOAD, lbl_imod_bad_magic_run

    /* ------------------------------------------------------------------------
     * 3. Mismatched mod_id (251 instead of 250) -> ITTY_ERR_LOAD
     * ------------------------------------------------------------------------ */
    la      a0, _bc_imod_valid
    la      a1, _bc_imod_valid_end
    sub     a1, a1, a0
    call    _build_imod_bundle
    mv      s0, a0
    li      t0, 251
    sh      t0, IMOD_HDR_OFF_MOD_ID(s0)

    la      a0, _imod_test_host_ops
    li      a1, 0
    la      a2, imod_test_blob
    li      a3, 0
    li      a4, 0
    la      a5, imod_test_arena
    li      a6, IMOD_TEST_ARENA_SZ
    call    itty_vm_run
    TEST_ASSERT_EQ_IMM a0, ITTY_ERR_LOAD, lbl_imod_mismatch

    /* ------------------------------------------------------------------------
     * 4. Out-of-bounds fn_idx (fn 99 on 2-fn module) -> ITTY_ERR_CALL
     * ------------------------------------------------------------------------ */
    la      a0, _bc_imod_bad_fn
    la      a1, _bc_imod_bad_fn_end
    sub     a1, a1, a0
    call    _build_imod_bundle

    la      a0, _imod_test_host_ops
    li      a1, 0
    la      a2, imod_test_blob
    li      a3, 0
    li      a4, 0
    la      a5, imod_test_arena
    li      a6, IMOD_TEST_ARENA_SZ
    call    itty_vm_run
    TEST_ASSERT_EQ_IMM a0, ITTY_ERR_CALL, lbl_imod_bad_fn

    la      a0, str_imod_pass
    call    test_pass

    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size test_itty_imod_unit, . - test_itty_imod_unit

/* ============================================================================
 * Hand-Assembled Bytecode Programs & Test Buffers
 * ============================================================================ */
.section .rodata.itty_imod_test, "a", @progbits
.balign 4
_imod_test_host_ops:
    .word   0, 0, 0, 0, 0

_bc_imod_valid:
    /* exit(add_state(7) + slen(hello())) after add_state(5) */
    .byte   OP_CONST_EXT, TEST_IMOD_ID, 0
    .byte   OP_CONST_I8, 5
    .byte   OP_CALL, 1
    .byte   OP_POP
    .byte   OP_CONST_BUILTIN, ITTY_BI_EXIT
    .byte   OP_CONST_EXT, TEST_IMOD_ID, 0
    .byte   OP_CONST_I8, 7
    .byte   OP_CALL, 1                  /* pushes 22 */
    .byte   OP_CONST_BUILTIN, ITTY_BI_SLEN
    .byte   OP_CONST_EXT, TEST_IMOD_ID, 1
    .byte   OP_CALL, 0                  /* pushes "hi" */
    .byte   OP_CALL, 1                  /* pushes 2 */
    .byte   OP_BINOP, ITTY_BI_ADD       /* pushes 24 */
    .byte   OP_CALL, 1                  /* exit(24) */
    .byte   OP_HALT_MOD
_bc_imod_valid_end:

_bc_imod_bad_fn:
    .byte   OP_CONST_EXT, TEST_IMOD_ID, 99
    .byte   OP_CALL, 0
    .byte   OP_HALT_MOD
_bc_imod_bad_fn_end:

str_imod_pass:          .asciz "itty_imod unit tests"
lbl_imod_end_ok:        .asciz "imod_end_ok"
lbl_imod_end_ptr:       .asciz "imod_end_ptr"
lbl_imod_run_ok:        .asciz "imod_run_ok"
lbl_imod_bad_magic_end: .asciz "imod_bad_magic_end"
lbl_imod_bad_magic_run: .asciz "imod_bad_magic_run"
lbl_imod_mismatch:      .asciz "imod_mismatch"
lbl_imod_bad_fn:        .asciz "imod_bad_fn"

.section .bss.itty_imod_test, "aw", @nobits
.balign 16
imod_test_blob:     .space  IMOD_TEST_BLOB_SZ
.balign 16
imod_test_arena:    .space  IMOD_TEST_ARENA_SZ
