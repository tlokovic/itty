/*
 * ============================================================================
 * Stage 1 Unit Tests — Cheney GC & Resizable Str/Vec (`itty_gc_test.S`)
 * ============================================================================
 */

#include "itty_val.h"
#include "test_harness.h"

.section .bss.itty_gc_test, "aw", @nobits
.balign 16
gc_test_ctx:
    .space  ITTY_GC_CTX_SIZE
gc_test_roots:
    .space  16                      /* 4 fixed root words */
gc_test_vstack:
    .space  16                      /* 4 value-stack words */
gc_test_cstack:
    .space  16                      /* 2 call frames (8 B each) */

TEST_GUARDED_BUF gc_test_arena, 512 /* 256 B per semi-space */

.section .text.test_itty_gc_unit, "ax", @progbits
.global test_itty_gc_unit
.type   test_itty_gc_unit, @function
test_itty_gc_unit:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)

    /* Initialize arena canaries */
    la      a0, gc_test_arena
    li      a1, 512
    call    test_canary_init

    /* 1. Init on unaligned base (+3) -> aligns up to +8, leaves 504B -> 496B -> 248B/half */
    la      a0, gc_test_ctx
    la      a1, gc_test_arena
    addi    a1, a1, 3
    li      a2, 509
    TEST_CALL itty_gc_init
    TEST_ASSERT_EQ_IMM a0, 248, lbl_init_unaligned

    /* Re-init cleanly on 512 B -> 256 B per semi-space */
    la      s0, gc_test_ctx
    mv      a0, s0
    la      a1, gc_test_arena
    li      a2, 512
    TEST_CALL itty_gc_init
    TEST_ASSERT_EQ_IMM a0, 256, lbl_init_256

    /* Wire up roots, vstack, cstack */
    la      t0, gc_test_roots
    sw      zero,  0(t0)
    sw      zero,  4(t0)
    sw      zero,  8(t0)
    sw      zero, 12(t0)
    sw      t0, ITTY_GC_OFF_ROOTS_PTR(s0)
    li      t1, 4
    sw      t1, ITTY_GC_OFF_ROOTS_COUNT(s0)

    la      t0, gc_test_vstack
    sw      t0, ITTY_GC_OFF_VSTACK_BASE(s0)
    sw      t0, ITTY_GC_OFF_VSTACK_PTR(s0)

    la      t0, gc_test_cstack
    sw      t0, ITTY_GC_OFF_CSTACK_BASE(s0)
    sw      t0, ITTY_GC_OFF_CSTACK_PTR(s0)

    /* 2. Garbage reclamation: allocate 30 x 16B unreachable Strs (> 256 B) */
    li      s1, 30
.Lgc_churn:
    mv      a0, s0
    li      a1, 0
    li      a2, 0
    TEST_CALL itty_str_new
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_churn_ok
    andi    t0, a0, ITTY_TAG_MASK
    TEST_ASSERT_EQ_IMM t0, ITTY_TAG_OBJ, lbl_churn_tag
    addi    s1, s1, -1
    bnez    s1, .Lgc_churn

    lw      t0, ITTY_GC_OFF_GC_COUNT(s0)
    TEST_ASSERT_NEZ t0, lbl_churn_gc_ran

    /* 3. Shared DAG identity + cyclic vector + all 3 root sets across GC */
    mv      a0, s0
    li      a1, 3
    li      a2, 'A'
    TEST_CALL itty_str_new
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_dag_str_ok
    la      t0, gc_test_roots
    sw      a0, 0(t0)               /* roots[0] = Str("AAA") */

    mv      a0, s0
    li      a1, 0
    TEST_CALL itty_vec_new
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_dag_vec_ok
    la      t0, gc_test_vstack
    sw      a0, 0(t0)               /* vstack[0] = Vec() */
    addi    t0, t0, 4
    sw      t0, ITTY_GC_OFF_VSTACK_PTR(s0)

    /* Push shared Str twice AND push Vec into itself (cycle!) */
    mv      a0, s0
    la      t0, gc_test_vstack
    lw      a1, 0(t0)
    la      t1, gc_test_roots
    lw      a2, 0(t1)
    TEST_CALL itty_vec_push
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_dag_p1
    la      t0, gc_test_vstack
    sw      a0, 0(t0)

    mv      a0, s0
    mv      a1, a0
    la      t0, gc_test_vstack
    lw      a1, 0(t0)
    la      t1, gc_test_roots
    lw      a2, 0(t1)
    TEST_CALL itty_vec_push
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_dag_p2
    la      t0, gc_test_vstack
    sw      a0, 0(t0)

    mv      a0, s0
    la      t0, gc_test_vstack
    lw      a1, 0(t0)
    mv      a2, a1                  /* cyclic self-reference! */
    TEST_CALL itty_vec_push
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_dag_p3
    la      t0, gc_test_vstack
    sw      a0, 0(t0)

    /* Also put an Env-like object in cstack[0].saved_env */
    mv      a0, s0
    li      a1, (1 << ITTY_HDR_CNT_SHIFT) | ITTY_HDR_ENV
    li      a2, 8
    TEST_CALL itty_alloc_obj
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_cstack_env
    la      t0, gc_test_cstack
    li      t1, 0x12345678
    sw      t1, ITTY_CFRAME_OFF_IP(t0)
    sw      a0, ITTY_CFRAME_OFF_ENV(t0)
    addi    t0, t0, ITTY_CFRAME_SIZE
    sw      t0, ITTY_GC_OFF_CSTACK_PTR(s0)

    /* Force 3 consecutive collections (flips back and forth) */
    mv      a0, s0
    TEST_CALL itty_gc_collect
    mv      a0, s0
    TEST_CALL itty_gc_collect
    mv      a0, s0
    TEST_CALL itty_gc_collect

    /* Verify DAG identity: v[0] == v[1] == roots[0], v[2] == v */
    la      t0, gc_test_vstack
    lw      s1, 0(t0)               /* v */
    la      t1, gc_test_roots
    lw      s2, 0(t1)               /* s */

    lw      t2, ITTY_VEC_OFF_BUF(s1)
    lw      t3, (ITTY_VALBUF_OFF_DATA + 0)(t2)
    TEST_ASSERT_EQ t3, s2, lbl_dag_eq0
    lw      t3, (ITTY_VALBUF_OFF_DATA + 4)(t2)
    TEST_ASSERT_EQ t3, s2, lbl_dag_eq1
    lw      t3, (ITTY_VALBUF_OFF_DATA + 8)(t2)
    TEST_ASSERT_EQ t3, s1, lbl_cycle_eq

    /* Verify Str bytes survived intact */
    lw      t2, ITTY_STR_OFF_BUF(s2)
    lbu     t3, (ITTY_RAWBUF_OFF_DATA + 0)(t2)
    TEST_ASSERT_EQ_IMM t3, 'A', lbl_str_b0
    lbu     t3, (ITTY_RAWBUF_OFF_DATA + 2)(t2)
    TEST_ASSERT_EQ_IMM t3, 'A', lbl_str_b2

    /* Verify cstack saved_ip untouched & saved_env valid */
    la      t0, gc_test_cstack
    lw      t1, ITTY_CFRAME_OFF_IP(t0)
    TEST_ASSERT_EQ_IMM t1, 0x12345678, lbl_cstack_ip
    lw      t1, ITTY_CFRAME_OFF_ENV(t0)
    andi    t2, t1, ITTY_TAG_MASK
    TEST_ASSERT_EQ_IMM t2, ITTY_TAG_OBJ, lbl_cstack_env_tag

    /* 4. Resizable Str push/pop growth (0 -> 8 -> 16 -> 32) + error cases */
    /* Clear vstack/cstack/roots first */
    la      t0, gc_test_roots
    sw      zero, 0(t0)
    la      t0, gc_test_vstack
    sw      t0, ITTY_GC_OFF_VSTACK_PTR(s0)
    la      t0, gc_test_cstack
    sw      t0, ITTY_GC_OFF_CSTACK_PTR(s0)

    mv      a0, s0
    li      a1, -1
    li      a2, 0
    TEST_CALL itty_str_new
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_str_neg_len

    mv      a0, s0
    li      a1, 0
    li      a2, 0
    TEST_CALL itty_str_new
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_str_grow_new
    la      t0, gc_test_roots
    sw      a0, 0(t0)

    /* Pop on empty string -> ERR_DOMAIN */
    TEST_CALL itty_str_pop
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_str_pop_empty

    /* Push 20 bytes (0..19) */
    li      s1, 0
.Lstr_push_loop:
    mv      a0, s0
    la      t0, gc_test_roots
    lw      a1, 0(t0)
    mv      a2, s1
    TEST_CALL itty_str_push
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_str_push_ok
    la      t0, gc_test_roots
    sw      a0, 0(t0)
    addi    s1, s1, 1
    li      t1, 20
    bltu    s1, t1, .Lstr_push_loop

    la      t0, gc_test_roots
    lw      a0, 0(t0)
    lw      t1, ITTY_STR_OFF_LEN(a0)
    TEST_ASSERT_EQ_IMM t1, (20 << 1), lbl_str_len20

    /* Pop last byte (19) */
    TEST_CALL itty_str_pop
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_str_pop_ok
    TEST_ASSERT_EQ_IMM a0, (19 << 1), lbl_str_pop_val

    /* 5. Vec pop clears dead slot + empty pop -> ERR_DOMAIN */
    mv      a0, s0
    li      a1, 0
    TEST_CALL itty_vec_new
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_vp_new
    la      t0, gc_test_roots
    sw      a0, 0(t0)

    TEST_CALL itty_vec_pop
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_DOMAIN, lbl_vp_empty

    mv      a0, s0
    la      t0, gc_test_roots
    lw      a1, 0(t0)
    li      a2, (99 << 1)
    TEST_CALL itty_vec_push
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_vp_push
    la      t0, gc_test_roots
    sw      a0, 0(t0)

    TEST_CALL itty_vec_pop
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_OK, lbl_vp_pop_ok
    TEST_ASSERT_EQ_IMM a0, (99 << 1), lbl_vp_pop_val
    la      t0, gc_test_roots
    lw      t1, 0(t0)
    lw      t2, ITTY_VEC_OFF_BUF(t1)
    lw      t3, ITTY_VALBUF_OFF_DATA(t2)
    TEST_ASSERT_EQ_IMM t3, 0, lbl_vp_slot_cleared

    /* 6. OOM test: request 300-byte string in 256-byte semi-space */
    mv      a0, s0
    li      a1, 300
    li      a2, 0
    TEST_CALL itty_str_new
    TEST_ASSERT_EQ_IMM a1, ITTY_ERR_RESOURCE, lbl_oom

    /* Check buffer canaries around arena */
    la      a0, gc_test_arena
    li      a1, 512
    la      a2, lbl_canary
    call    test_canary_check

    la      a0, lbl_gc_suite
    call    test_pass

    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size test_itty_gc_unit, . - test_itty_gc_unit

.section .rodata
lbl_gc_suite:           .asciz "itty_gc"
lbl_init_unaligned:     .asciz "gc_init_unaligned"
lbl_init_256:           .asciz "gc_init_256"
lbl_churn_ok:           .asciz "gc_churn_ok"
lbl_churn_tag:          .asciz "gc_churn_tag"
lbl_churn_gc_ran:       .asciz "gc_churn_gc_ran"
lbl_dag_str_ok:         .asciz "gc_dag_str_ok"
lbl_dag_vec_ok:         .asciz "gc_dag_vec_ok"
lbl_dag_p1:             .asciz "gc_dag_p1"
lbl_dag_p2:             .asciz "gc_dag_p2"
lbl_dag_p3:             .asciz "gc_dag_p3"
lbl_cstack_env:         .asciz "gc_cstack_env"
lbl_dag_eq0:            .asciz "gc_dag_eq0"
lbl_dag_eq1:            .asciz "gc_dag_eq1"
lbl_cycle_eq:           .asciz "gc_cycle_eq"
lbl_str_b0:             .asciz "gc_str_b0"
lbl_str_b2:             .asciz "gc_str_b2"
lbl_cstack_ip:          .asciz "gc_cstack_ip"
lbl_cstack_env_tag:     .asciz "gc_cstack_env_tag"
lbl_str_neg_len:        .asciz "gc_str_neg_len"
lbl_str_grow_new:       .asciz "gc_str_grow_new"
lbl_str_pop_empty:      .asciz "gc_str_pop_empty"
lbl_str_push_ok:        .asciz "gc_str_push_ok"
lbl_str_len20:          .asciz "gc_str_len20"
lbl_str_pop_ok:         .asciz "gc_str_pop_ok"
lbl_str_pop_val:        .asciz "gc_str_pop_val"
lbl_vp_new:             .asciz "gc_vp_new"
lbl_vp_empty:           .asciz "gc_vp_empty"
lbl_vp_push:            .asciz "gc_vp_push"
lbl_vp_pop_ok:          .asciz "gc_vp_pop_ok"
lbl_vp_pop_val:         .asciz "gc_vp_pop_val"
lbl_vp_slot_cleared:    .asciz "gc_vp_slot_cleared"
lbl_oom:                .asciz "gc_oom"
lbl_canary:             .asciz "gc_arena_canary"
