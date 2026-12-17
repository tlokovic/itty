/*
 * ============================================================================
 * Itty Oasis32 Bindings — Portable `time` Module (`itty_mod_time.S`)
 * ============================================================================
 * Backed by `BIOS_TIME_US` (64-bit monotonic 1 MHz clock) and `DOS_SYS_YIELD`.
 *
 * Exports (all zero-allocation):
 *   ms()                -> int (0..2^30-1, wraps ~12.4 days)
 *   us()                -> int (0..2^30-1, wraps ~17.9 min)
 *   elapsed(now, prev)  -> int ((now - prev) & 0x3FFFFFFF)
 *   sleep_ms(ms)        -> null (cooperatively yields every ~16 ms)
 *   sleep_us(us)        -> null (cooperatively yields every ~16 ms)
 *
 * ZERO `.bss` (8-byte `start_us` lives in `.data` for `itty_vm_stub`).
 * ============================================================================
 */

#include "dos_abi.h"
#include "itty_vm.h"

#define TIME_MASK30             0x3FFFFFFF
#define TIME_YIELD_STEP_US      16000
#define TIME_STATE_SIZE         8

.section .imod_hdr, "a", @progbits
.balign 4
.global _imod_hdr
_imod_hdr:
    .word   IMOD_MAGIC
    .half   ITTY_MOD_TIME
    .half   5
    .word   _imod_total_size
    .word   itty_mod_time_init - _imod_base
    .word   TIME_STATE_SIZE
    .word   itty_bi_time_ms - _imod_base
    .word   itty_bi_time_us - _imod_base
    .word   itty_bi_time_elapsed - _imod_base
    .word   itty_bi_time_sleep_ms - _imod_base
    .word   itty_bi_time_sleep_us - _imod_base

/* ----------------------------------------------------------------------------
 * itty_mod_time_init(a0 = vm, a1 = state_ptr) — anchor 64-bit start_us
 * ---------------------------------------------------------------------------- */
.section .text.itty_mod_time_init, "ax", @progbits
.global itty_mod_time_init
.type   itty_mod_time_init, @function
itty_mod_time_init:
    addi    sp, sp, -16
    sw      s0, 12(sp)
    mv      s0, a1                  /* state_ptr (preserved across ecall) */
    li      a7, BIOS_TIME_US
    ecall
    sw      a0, 0(s0)
    sw      a1, 4(s0)
    lw      s0, 12(sp)
    addi    sp, sp, 16
    ret
.size itty_mod_time_init, . - itty_mod_time_init

/* ----------------------------------------------------------------------------
 * Internal: _time_delta_us(a0 = vm) -> (a0 = delta_lo, a1 = delta_hi)
 * ---------------------------------------------------------------------------- */
.section .text._time_delta_us, "ax", @progbits
.type   _time_delta_us, @function
_time_delta_us:
    addi    sp, sp, -16
    sw      s0, 12(sp)
    mv      s0, a0                  /* vm (preserved across ecall) */
    li      a7, BIOS_TIME_US
    ecall                           /* a0 = now_lo, a1 = now_hi */
    lw      t0, VM_OFF_MOD_TABLE(s0)
    lw      t0, (VM_MODTBL_OFF_ENTRIES + ITTY_MOD_TIME * VM_MODTBL_ENTRY_SIZE + VM_MODTBL_ENTRY_OFF_STATE)(t0)
    lw      t1, 0(t0)               /* start_lo */
    lw      t2, 4(t0)               /* start_hi */
    sltu    t3, a0, t1              /* borrow */
    sub     a0, a0, t1              /* delta_lo */
    sub     a1, a1, t2
    sub     a1, a1, t3              /* delta_hi */
    lw      s0, 12(sp)
    addi    sp, sp, 16
    ret
.size _time_delta_us, . - _time_delta_us

/* ----------------------------------------------------------------------------
 * itty_bi_time_ms(a0=vm, a1=bi_id, a2=args, a3=argc) -> (a0=fixnum, a1=err)
 *   Computes ((delta_hi * 2^32 + delta_lo) / 1000) & 0x3FFFFFFF.
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_time_ms, "ax", @progbits
.global itty_bi_time_ms
.type   itty_bi_time_ms, @function
itty_bi_time_ms:
    bnez    a3, .Ltm_call
    addi    sp, sp, -16
    sw      ra, 12(sp)
    call    _time_delta_us          /* a0 = lo, a1 = hi */

    li      t0, 1000
    bnez    a1, .Ltm_wide
    divu    a0, a0, t0
    j       .Ltm_mask

.Ltm_wide:
    /* Since q_hi * 2^32 == 0 (mod 2^30), reduce hi mod 1000 first */
    remu    t1, a1, t0              /* rem = hi % 1000 (0..999) */
    li      t2, 0                   /* q = 0 */
    li      t3, 32                  /* 32 bits of lo */
.Ltm_div:
    slli    t1, t1, 1
    srli    t4, a0, 31
    or      t1, t1, t4
    slli    a0, a0, 1
    slli    t2, t2, 1
    bltu    t1, t0, .Ltm_next
    sub     t1, t1, t0
    ori     t2, t2, 1
.Ltm_next:
    addi    t3, t3, -1
    bnez    t3, .Ltm_div
    mv      a0, t2

.Ltm_mask:
    li      t0, TIME_MASK30
    and     a0, a0, t0
    slli    a0, a0, 1               /* tagged fixnum */
    li      a1, ITTY_ERR_OK
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Ltm_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.size itty_bi_time_ms, . - itty_bi_time_ms

/* ----------------------------------------------------------------------------
 * itty_bi_time_us(a0=vm, a1=bi_id, a2=args, a3=argc) -> (a0=fixnum, a1=err)
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_time_us, "ax", @progbits
.global itty_bi_time_us
.type   itty_bi_time_us, @function
itty_bi_time_us:
    bnez    a3, .Ltu_call
    addi    sp, sp, -16
    sw      ra, 12(sp)
    call    _time_delta_us          /* a0 = lo */
    li      t0, TIME_MASK30
    and     a0, a0, t0
    slli    a0, a0, 1               /* tagged fixnum */
    li      a1, ITTY_ERR_OK
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Ltu_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.size itty_bi_time_us, . - itty_bi_time_us

/* ----------------------------------------------------------------------------
 * itty_bi_time_elapsed(a0=vm, a1=bi_id, a2=args, a3=argc) -> (a0=fixnum, a1=err)
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_time_elapsed, "ax", @progbits
.global itty_bi_time_elapsed
.type   itty_bi_time_elapsed, @function
itty_bi_time_elapsed:
    li      t0, 2
    bne     a3, t0, .Lte_call
    lw      t1, 0(a2)               /* now (tagged) */
    lw      t2, 4(a2)               /* prev (tagged) */
    or      t3, t1, t2
    andi    t3, t3, 1
    bnez    t3, .Lte_type
    srai    t1, t1, 1
    srai    t2, t2, 1
    sub     a0, t1, t2
    li      t0, TIME_MASK30
    and     a0, a0, t0
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    ret
.Lte_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.Lte_type:
    li      a0, 0
    li      a1, ITTY_ERR_TYPE
    ret
.size itty_bi_time_elapsed, . - itty_bi_time_elapsed

/* ----------------------------------------------------------------------------
 * Internal: _time_sleep_u64(a0 = delay_lo, a1 = delay_hi)
 *   Spins on BIOS_TIME_US until `delay` microseconds have elapsed,
 *   cooperatively calling DOS_SYS_YIELD every ~16 ms (TIME_YIELD_STEP_US).
 * ---------------------------------------------------------------------------- */
.section .text._time_sleep_u64, "ax", @progbits
.type   _time_sleep_u64, @function
_time_sleep_u64:
    or      t0, a0, a1
    beqz    t0, .Lts_ret_early

    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)              /* target_lo */
    sw      s1, 20(sp)              /* target_hi */
    sw      s2, 16(sp)              /* last_yield_lo */
    sw      s3, 12(sp)              /* delay_lo / tmp */

    mv      s0, a0                  /* delay_lo */
    mv      s1, a1                  /* delay_hi */
    li      a7, BIOS_TIME_US
    ecall                           /* a0 = start_lo, a1 = start_hi */
    mv      s2, a0                  /* last_yield_lo = start_lo */

    add     t0, a0, s0              /* target_lo = start_lo + delay_lo */
    sltu    t1, t0, a0              /* carry */
    add     s1, a1, s1
    add     s1, s1, t1              /* target_hi */
    mv      s0, t0

.Lts_spin:
    li      a7, BIOS_TIME_US
    ecall                           /* a0 = now_lo, a1 = now_hi */

    /* Done when (now_hi > target_hi) || (now_hi == target_hi && now_lo >= target_lo) */
    bgtu    a1, s1, .Lts_done
    bltu    a1, s1, .Lts_chk_yield
    bgeu    a0, s0, .Lts_done

.Lts_chk_yield:
    sub     t0, a0, s2              /* elapsed since last yield (mod 2^32) */
    li      t1, TIME_YIELD_STEP_US
    bltu    t0, t1, .Lts_spin
    mv      s2, a0
    li      a7, DOS_SYS_YIELD
    ecall
    j       .Lts_spin

.Lts_done:
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
.Lts_ret_early:
    ret
.size _time_sleep_u64, . - _time_sleep_u64

/* ----------------------------------------------------------------------------
 * itty_bi_time_sleep_ms(a0=vm, a1=bi_id, a2=args, a3=argc) -> (a0=null, a1=err)
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_time_sleep_ms, "ax", @progbits
.global itty_bi_time_sleep_ms
.type   itty_bi_time_sleep_ms, @function
itty_bi_time_sleep_ms:
    li      t0, 1
    bne     a3, t0, .Ltsm_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Ltsm_type
    srai    t1, t1, 1               /* ms (signed 31-bit) */
    bltz    t1, .Ltsm_domain

    addi    sp, sp, -16
    sw      ra, 12(sp)
    li      t2, 1000
    mul     a0, t1, t2              /* delay_lo = (ms * 1000) low 32 */
    mulhu   a1, t1, t2              /* delay_hi = (ms * 1000) high 32 */
    call    _time_sleep_u64
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Ltsm_call:
    li      a0, 0; li a1, ITTY_ERR_CALL; ret
.Ltsm_type:
    li      a0, 0; li a1, ITTY_ERR_TYPE; ret
.Ltsm_domain:
    li      a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_time_sleep_ms, . - itty_bi_time_sleep_ms

/* ----------------------------------------------------------------------------
 * itty_bi_time_sleep_us(a0=vm, a1=bi_id, a2=args, a3=argc) -> (a0=null, a1=err)
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_time_sleep_us, "ax", @progbits
.global itty_bi_time_sleep_us
.type   itty_bi_time_sleep_us, @function
itty_bi_time_sleep_us:
    li      t0, 1
    bne     a3, t0, .Ltsu_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Ltsu_type
    srai    t1, t1, 1               /* us (signed 31-bit) */
    bltz    t1, .Ltsu_domain

    addi    sp, sp, -16
    sw      ra, 12(sp)
    mv      a0, t1                  /* delay_lo */
    li      a1, 0                   /* delay_hi */
    call    _time_sleep_u64
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Ltsu_call:
    li      a0, 0; li a1, ITTY_ERR_CALL; ret
.Ltsu_type:
    li      a0, 0; li a1, ITTY_ERR_TYPE; ret
.Ltsu_domain:
    li      a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_time_sleep_us, . - itty_bi_time_sleep_us
