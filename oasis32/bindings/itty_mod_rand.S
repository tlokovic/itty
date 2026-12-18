/*
 * ============================================================================
 * Itty Oasis32 Bindings — Portable `rand` Module (`itty_mod_rand.S`)
 * ============================================================================
 * Thin PIC `.imod` wrapper over `Oasis32/lib/rand` (`oasis32_rand`) and
 * `BIOS_TIME_US`. Stores the 16-byte `xoshiro128++` state directly in a
 * 16-byte Itty `Str` (`RawBuf` payload is 4-byte aligned, zero copy).
 *
 * Exports (zero `.bss`, zero `state_size`; all except `new` zero-allocation):
 *   0: new(seed)          -> str (16 B)
 *   1: entropy()          -> int (30-bit non-negative)
 *   2: next(r)            -> int (30-bit non-negative, u32 >> 2)
 *   3: next_signed(r)     -> int (31-bit signed, int32(u32) >> 1)
 *   4: range(r, lo, hi)   -> int ([lo, hi), unbiased)
 *   5: bool(r)            -> bool ((u32 >> 31) != 0)
 *   6: pick(r, v)         -> elem (v[range(r, 0, vlen(v))])
 *   7: shuffle(r, v)      -> null (in-place downward Fisher-Yates)
 *
 * Reference: helpfiles/itty-rand.txt, Oasis32/lib/rand/include/rand.h
 * ============================================================================
 */

#include "abi/bios_abi.h"
#include "rand.h"
#include "itty_vm.h"

.section .imod_hdr, "a", @progbits
.balign 4
.global _imod_hdr
_imod_hdr:
    .word   IMOD_MAGIC
    .half   ITTY_MOD_RAND
    .half   8
    .word   _imod_total_size
    .word   0                       /* init_off */
    .word   0                       /* state_size */
    .word   itty_bi_rand_new - _imod_base
    .word   itty_bi_rand_entropy - _imod_base
    .word   itty_bi_rand_next - _imod_base
    .word   itty_bi_rand_next_signed - _imod_base
    .word   itty_bi_rand_range - _imod_base
    .word   itty_bi_rand_bool - _imod_base
    .word   itty_bi_rand_pick - _imod_base
    .word   itty_bi_rand_shuffle - _imod_base

/* ----------------------------------------------------------------------------
 * Internal leaf helper: _rng_state_ptr(a0 = val)
 *   -> (a0 = raw_16b_ptr, a1 = ITTY_ERR_OK | ERR_TYPE | ERR_DOMAIN)
 *   Validates `isstr(val)`, `slen(val) == 16`, and non-zero state.
 * ---------------------------------------------------------------------------- */
.section .text._rng_helpers, "ax", @progbits

.type   _rng_state_ptr, @function
_rng_state_ptr:
    andi    t0, a0, ITTY_TAG_MASK
    li      t1, ITTY_TAG_OBJ
    bne     t0, t1, .Lrsp_type
    lw      t0, ITTY_OBJ_OFF_HDR(a0)
    andi    t0, t0, ITTY_HDR_TYPE_MASK
    li      t1, ITTY_HDR_STR
    bne     t0, t1, .Lrsp_type

    lw      t0, ITTY_STR_OFF_LEN(a0)
    li      t1, (RAND_STATE_SIZE << 1)
    bne     t0, t1, .Lrsp_dom

    lw      t0, ITTY_STR_OFF_BUF(a0)
    addi    t0, t0, ITTY_RAWBUF_OFF_DATA
    lw      t1, 0(t0)
    lw      t2, 4(t0)
    or      t1, t1, t2
    lw      t2, 8(t0)
    or      t1, t1, t2
    lw      t2, 12(t0)
    or      t1, t1, t2
    beqz    t1, .Lrsp_dom

    mv      a0, t0
    li      a1, ITTY_ERR_OK
    ret
.Lrsp_type:
    li      a0, 0
    li      a1, ITTY_ERR_TYPE
    ret
.Lrsp_dom:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.size _rng_state_ptr, . - _rng_state_ptr

/* Internal leaf helper: _rng_vec_info(a0 = val)
 *   -> (a0 = data_ptr, a1 = len_raw, a2 = ITTY_ERR_OK | ERR_TYPE)
 */
.type   _rng_vec_info, @function
_rng_vec_info:
    andi    t0, a0, ITTY_TAG_MASK
    li      t1, ITTY_TAG_OBJ
    bne     t0, t1, .Lrvi_type
    lw      t0, ITTY_OBJ_OFF_HDR(a0)
    andi    t0, t0, ITTY_HDR_TYPE_MASK
    li      t1, ITTY_HDR_VEC
    bne     t0, t1, .Lrvi_type

    lw      a1, ITTY_VEC_OFF_LEN(a0)
    srli    a1, a1, 1
    beqz    a1, .Lrvi_empty
    lw      a0, ITTY_VEC_OFF_BUF(a0)
    addi    a0, a0, ITTY_VALBUF_OFF_DATA
    li      a2, ITTY_ERR_OK
    ret
.Lrvi_empty:
    li      a0, 0
    li      a2, ITTY_ERR_OK
    ret
.Lrvi_type:
    li      a0, 0
    li      a1, 0
    li      a2, ITTY_ERR_TYPE
    ret
.size _rng_vec_info, . - _rng_vec_info


/* ----------------------------------------------------------------------------
 * 0: new(seed) -> 16-byte str
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_rand_new, "ax", @progbits
.global itty_bi_rand_new
.type   itty_bi_rand_new, @function
itty_bi_rand_new:
    li      t0, 1
    bne     a3, t0, .Lrn_call
    lw      t0, 0(a2)
    andi    t1, t0, 1
    bnez    t1, .Lrn_type

    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    srai    s1, t0, 1               /* seed32 (31-bit sign-extended) */

    /* Allocate 16-byte Str via vm_api->str_new(vm, 16, 0) */
    lw      t2, VM_OFF_API_TABLE(a0)
    lw      t2, VM_API_OFF_STR_NEW(t2)
    li      a1, RAND_STATE_SIZE
    li      a2, 0
    jalr    ra, t2, 0
    bnez    a1, .Lrn_ret
    mv      s0, a0                  /* str_val */

    lw      a0, ITTY_STR_OFF_BUF(s0)
    addi    a0, a0, ITTY_RAWBUF_OFF_DATA
    mv      a1, s1
    call    rand_seed

    mv      a0, s0
    li      a1, ITTY_ERR_OK
.Lrn_ret:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Lrn_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.Lrn_type:
    li      a0, 0
    li      a1, ITTY_ERR_TYPE
    ret
.size itty_bi_rand_new, . - itty_bi_rand_new


/* ----------------------------------------------------------------------------
 * 1: entropy() -> 30-bit non-negative int (raw BIOS_TIME_US & 0x3FFFFFFF)
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_rand_entropy, "ax", @progbits
.global itty_bi_rand_entropy
.type   itty_bi_rand_entropy, @function
itty_bi_rand_entropy:
    bnez    a3, .Lre_call
    li      a7, BIOS_TIME_US
    ecall                           /* a0 = us_lo, a1 = us_hi */
    slli    a0, a0, 2               /* clear bits 31..30 */
    srli    a0, a0, 1               /* tagged 30-bit non-negative fixnum */
    li      a1, ITTY_ERR_OK
    ret
.Lre_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.size itty_bi_rand_entropy, . - itty_bi_rand_entropy


/* ----------------------------------------------------------------------------
 * 2: next(r) -> 30-bit non-negative int (u32 >> 2)
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_rand_next, "ax", @progbits
.global itty_bi_rand_next
.type   itty_bi_rand_next, @function
itty_bi_rand_next:
    li      t0, 1
    bne     a3, t0, .Lrx_call

    addi    sp, sp, -16
    sw      ra, 12(sp)
    lw      a0, 0(a2)
    call    _rng_state_ptr
    bnez    a1, .Lrx_ret
    call    rand_next_u32
    srli    a0, a0, 2
    slli    a0, a0, 1               /* tagged fixnum */
    li      a1, ITTY_ERR_OK
.Lrx_ret:
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Lrx_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.size itty_bi_rand_next, . - itty_bi_rand_next


/* ----------------------------------------------------------------------------
 * 3: next_signed(r) -> 31-bit signed int (int32(u32) >> 1)
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_rand_next_signed, "ax", @progbits
.global itty_bi_rand_next_signed
.type   itty_bi_rand_next_signed, @function
itty_bi_rand_next_signed:
    li      t0, 1
    bne     a3, t0, .Lrns_call

    addi    sp, sp, -16
    sw      ra, 12(sp)
    lw      a0, 0(a2)
    call    _rng_state_ptr
    bnez    a1, .Lrns_ret
    call    rand_next_u32
    andi    a0, a0, -2              /* ((int32)u32 >> 1) << 1 */
    li      a1, ITTY_ERR_OK
.Lrns_ret:
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Lrns_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.size itty_bi_rand_next_signed, . - itty_bi_rand_next_signed


/* ----------------------------------------------------------------------------
 * 4: range(r, lo, hi) -> int in [lo, hi)
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_rand_range, "ax", @progbits
.global itty_bi_rand_range
.type   itty_bi_rand_range, @function
itty_bi_rand_range:
    li      t0, 3
    bne     a3, t0, .Lrr_call

    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    mv      s0, a2                  /* args */

    lw      a0, 0(s0)
    call    _rng_state_ptr
    bnez    a1, .Lrr_ret

    lw      t0, 4(s0)
    andi    t1, t0, 1
    bnez    t1, .Lrr_type
    lw      t2, 8(s0)
    andi    t1, t2, 1
    bnez    t1, .Lrr_type

    srai    a1, t0, 1               /* lo */
    srai    a2, t2, 1               /* hi */
    bge     a1, a2, .Lrr_dom

    call    rand_range               /* a0 = result in [lo, hi) */
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lrr_ret
.Lrr_type:
    li      a0, 0
    li      a1, ITTY_ERR_TYPE
    j       .Lrr_ret
.Lrr_dom:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
.Lrr_ret:
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Lrr_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.size itty_bi_rand_range, . - itty_bi_rand_range


/* ----------------------------------------------------------------------------
 * 5: bool(r) -> bool ((u32 >> 31) != 0)
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_rand_bool, "ax", @progbits
.global itty_bi_rand_bool
.type   itty_bi_rand_bool, @function
itty_bi_rand_bool:
    li      t0, 1
    bne     a3, t0, .Lrb_call

    addi    sp, sp, -16
    sw      ra, 12(sp)
    lw      a0, 0(a2)
    call    _rng_state_ptr
    bnez    a1, .Lrb_ret
    call    rand_next_u32
    srli    a0, a0, 31
    slli    a0, a0, 3
    addi    a0, a0, ITTY_VAL_FALSE
    li      a1, ITTY_ERR_OK
.Lrb_ret:
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Lrb_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.size itty_bi_rand_bool, . - itty_bi_rand_bool


/* ----------------------------------------------------------------------------
 * 6: pick(r, v) -> random element of non-empty vec v
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_rand_pick, "ax", @progbits
.global itty_bi_rand_pick
.type   itty_bi_rand_pick, @function
itty_bi_rand_pick:
    li      t0, 2
    bne     a3, t0, .Lrp_call

    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    mv      s0, a2                  /* args */

    lw      a0, 0(s0)
    call    _rng_state_ptr
    bnez    a1, .Lrp_ret
    mv      s1, a0                  /* state_ptr */

    lw      a0, 4(s0)
    call    _rng_vec_info           /* a0 = data_ptr, a1 = len, a2 = err */
    bnez    a2, .Lrp_type
    beqz    a1, .Lrp_dom
    mv      s0, a0                  /* data_ptr */

    mv      a0, s1
    mv      a2, a1                  /* hi = len */
    li      a1, 0                   /* lo = 0 */
    call    rand_range               /* a0 = j */

    slli    t0, a0, 2
    add     t0, s0, t0
    lw      a0, 0(t0)
    li      a1, ITTY_ERR_OK
    j       .Lrp_ret
.Lrp_type:
    li      a0, 0
    li      a1, ITTY_ERR_TYPE
    j       .Lrp_ret
.Lrp_dom:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
.Lrp_ret:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Lrp_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.size itty_bi_rand_pick, . - itty_bi_rand_pick


/* ----------------------------------------------------------------------------
 * 7: shuffle(r, v) -> null (in-place downward Fisher-Yates)
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_rand_shuffle, "ax", @progbits
.global itty_bi_rand_shuffle
.type   itty_bi_rand_shuffle, @function
itty_bi_rand_shuffle:
    li      t0, 2
    bne     a3, t0, .Lrsh_call

    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    mv      s0, a2                  /* args */

    lw      a0, 0(s0)
    call    _rng_state_ptr
    bnez    a1, .Lrsh_ret
    mv      s1, a0                  /* state_ptr */

    lw      a0, 4(s0)
    call    _rng_vec_info           /* a0 = data_ptr, a1 = len, a2 = err */
    bnez    a2, .Lrsh_type
    mv      s0, a0                  /* data_ptr */
    addi    s2, a1, -1              /* i = len - 1 */

.Lrsh_loop:
    blez    s2, .Lrsh_ok
    mv      a0, s1
    li      a1, 0
    addi    a2, s2, 1               /* hi = i + 1 */
    call    rand_range               /* a0 = j */

    slli    t0, s2, 2
    add     t0, s0, t0              /* &v[i] */
    slli    t1, a0, 2
    add     t1, s0, t1              /* &v[j] */
    lw      t2, 0(t0)
    lw      t3, 0(t1)
    sw      t3, 0(t0)
    sw      t2, 0(t1)

    addi    s2, s2, -1
    j       .Lrsh_loop

.Lrsh_ok:
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    j       .Lrsh_ret
.Lrsh_type:
    li      a0, 0
    li      a1, ITTY_ERR_TYPE
.Lrsh_ret:
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.Lrsh_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.size itty_bi_rand_shuffle, . - itty_bi_rand_shuffle
