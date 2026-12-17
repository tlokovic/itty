/*
 * ============================================================================
 * PIC `.imod` Test Fixture (`test_imod.S`)
 * ============================================================================
 * Built via `itty_add_imod` to exercise the full PIC `.imod` pipeline:
 *   - mod_id = 250, fn_count = 2, state_size = 4, init_off = _timod_init
 *   - fn 0: add_state(x) — adds int x to per-module state (initialized to 10)
 *           via `vm_api->mod_state` and returns new value.
 *   - fn 1: hello() — returns GC-allocated string "hi" using PC-relative
 *           `.rodata` and `vm_api->str_new`.
 * ============================================================================
 */

#include "itty_vm.h"

#define TEST_IMOD_ID        250

.section .imod_hdr, "a", @progbits
.balign 4
.global _imod_hdr
_imod_hdr:
    .word   IMOD_MAGIC
    .half   TEST_IMOD_ID
    .half   2                           /* fn_count */
    .word   _imod_total_size            /* linker-computed 16B-aligned size */
    .word   _timod_init - _imod_base
    .word   4                           /* state_size */
    .word   _timod_add_state - _imod_base
    .word   _timod_hello - _imod_base

/* ----------------------------------------------------------------------------
 * init(a0 = vm, a1 = state_ptr)
 * ---------------------------------------------------------------------------- */
.section .text._timod_init, "ax", @progbits
_timod_init:
    li      t0, 10
    sw      t0, 0(a1)
    ret

/* ----------------------------------------------------------------------------
 * fn 0: add_state(a0 = vm, a1 = bi_id, a2 = args_ptr, a3 = argc)
 *   -> (a0 = tagged_sum, a1 = err)
 * ---------------------------------------------------------------------------- */
.section .text._timod_add_state, "ax", @progbits
_timod_add_state:
    li      t0, 1
    bne     a3, t0, .Ltas_err_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Ltas_err_type

    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)

    srai    s0, t1, 1                   /* raw delta */
    lw      t0, VM_OFF_API_TABLE(a0)
    lw      t0, VM_API_OFF_MOD_STATE(t0)
    li      a1, TEST_IMOD_ID
    jalr    ra, t0, 0                   /* a0 = state_ptr */
    beqz    a0, .Ltas_err_call_sp

    lw      t1, 0(a0)
    add     t1, t1, s0
    sw      t1, 0(a0)
    slli    a0, t1, 1                   /* tagged fixnum */
    li      a1, ITTY_ERR_OK
    j       .Ltas_ret

.Ltas_err_call_sp:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
.Ltas_ret:
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret

.Ltas_err_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.Ltas_err_type:
    li      a0, 0
    li      a1, ITTY_ERR_TYPE
    ret

/* ----------------------------------------------------------------------------
 * fn 1: hello(a0 = vm, a1 = bi_id, a2 = args_ptr, a3 = argc)
 *   -> (a0 = Str("hi"), a1 = err)
 * ---------------------------------------------------------------------------- */
.section .text._timod_hello, "ax", @progbits
_timod_hello:
    bnez    a3, .Lth_err_call
    addi    sp, sp, -16
    sw      ra, 12(sp)

    /* itty_str_new(a0 = vm, a1 = len_raw (2), a2 = fill_byte (0)) */
    lw      t0, VM_OFF_API_TABLE(a0)
    lw      t0, VM_API_OFF_STR_NEW(t0)
    li      a1, 2
    li      a2, 0
    jalr    ra, t0, 0                   /* -> (a0 = str_val, a1 = err) */
    bnez    a1, .Lth_ret

    /* Copy "hi" from PC-relative .rodata into Str's RawBuf */
    lw      t0, ITTY_STR_OFF_BUF(a0)
    la      t1, _timod_str_hi
    lbu     t2, 0(t1)
    sb      t2, ITTY_RAWBUF_OFF_DATA(t0)
    lbu     t2, 1(t1)
    sb      t2, (ITTY_RAWBUF_OFF_DATA + 1)(t0)

.Lth_ret:
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret

.Lth_err_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret

.section .rodata._timod_str, "a", @progbits
_timod_str_hi:
    .ascii  "hi"
