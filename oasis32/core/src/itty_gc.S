/*
 * ============================================================================
 * Itty Runtime — Cheney Semi-Space Garbage Collector & Resizable Str/Vec
 * ============================================================================
 * Pure, stateless (context-driven) semi-space collector with O(1) auxiliary
 * stack and 8-byte aligned heap objects.
 *
 * Calling Convention (RISC-V ILP32):
 *   - All fallible routines return (a0 = result, a1 = ITTY_ERR_OK | ITTY_ERR_*)
 *   - Every function lives in its own `.section .text.<name>` for --gc-sections.
 *
 * Reference: oasis32/README.md §3–§4, core/include/itty_val.h
 * ============================================================================
 */

#include "itty_val.h"

.section .data.itty_obj_id, "aw", @progbits
.balign 4
.global _itty_next_obj_id
_itty_next_obj_id:  .word 1

/* ----------------------------------------------------------------------------
 * itty_gc_init(a0 = ctx, a1 = heap_base, a2 = heap_size) -> a0 = semi_size
 *   Zeroes `ctx`, aligns `heap_base` up to 8 bytes, and splits remaining bytes
 *   into two equal 8-byte-aligned semi-spaces (from-space & to-space).
 * ---------------------------------------------------------------------------- */
.section .text.itty_gc_init, "ax", @progbits
.global itty_gc_init
.type   itty_gc_init, @function
itty_gc_init:
    /* Zero 64-byte ctx */
    mv      t0, a0
    addi    t1, a0, ITTY_GC_CTX_SIZE
.Lgci_zero:
    sw      zero, 0(t0)
    addi    t0, t0, 4
    bltu    t0, t1, .Lgci_zero

    /* Align heap_base up to 8 bytes */
    add     t1, a1, a2              /* arena_end = heap_base + heap_size */
    addi    t0, a1, 7
    andi    t0, t0, -8              /* aligned_base */
    bgeu    t0, t1, .Lgci_empty

    sub     t2, t1, t0              /* usable bytes */
    andi    t2, t2, -16             /* multiple of 16 -> two 8B-aligned halves */
    srli    t2, t2, 1               /* semi_size */

    add     t3, t0, t2              /* from_limit == to_base */
    add     t4, t3, t2              /* to_limit */

    sw      t0, ITTY_GC_OFF_FROM_BASE(a0)
    sw      t3, ITTY_GC_OFF_FROM_LIMIT(a0)
    sw      t0, ITTY_GC_OFF_ALLOC_PTR(a0)
    sw      t3, ITTY_GC_OFF_TO_BASE(a0)
    sw      t4, ITTY_GC_OFF_TO_LIMIT(a0)
    mv      a0, t2
    ret

.Lgci_empty:
    li      a0, 0
    ret
.size itty_gc_init, . - itty_gc_init


/* ----------------------------------------------------------------------------
 * _itty_gc_evacuate (internal leaf helper for itty_gc_collect)
 *   In : a0 = tagged value, s1 = to_alloc
 *   Out: a0 = updated tagged value, s1 = updated to_alloc
 *   Clobbers: t0-t6
 * ---------------------------------------------------------------------------- */
.section .text.itty_gc_collect, "ax", @progbits
.type   _itty_gc_evacuate, @function
_itty_gc_evacuate:
    andi    t0, a0, ITTY_TAG_MASK
    li      t1, ITTY_TAG_OBJ
    bne     t0, t1, .Levac_done

    addi    t0, a0, -ITTY_TAG_OBJ   /* t0 = raw ptr in from-space */
    lw      t1, 0(t0)               /* t1 = word 0 (header or forwarding ptr) */
    andi    t2, t1, ITTY_TAG_MASK
    li      t3, ITTY_TAG_FWD
    bne     t2, t3, .Levac_copy

    /* Already forwarded: (new_raw | 7) - 4 == (new_raw | 3) */
    addi    a0, t1, -4
    ret

.Levac_copy:
    /* Compute aligned_size = align8(4 + (P ? 4*count : count)) */
    srli    t3, t1, ITTY_HDR_CNT_SHIFT
    andi    t4, t1, ITTY_HDR_TRACED
    beqz    t4, .Levac_raw
    slli    t3, t3, 2
.Levac_raw:
    addi    t2, t3, 11              /* 4 + payload_bytes + 7 */
    andi    t2, t2, -8              /* aligned_size (multiple of 8, >= 8) */

    /* Copy aligned_size bytes from t0 to s1 (8 bytes per iteration) */
    mv      t3, t0
    mv      t4, s1
    add     t5, s1, t2              /* new_to_alloc */
.Levac_loop:
    lw      t6, 0(t3)
    sw      t6, 0(t4)
    lw      t6, 4(t3)
    sw      t6, 4(t4)
    addi    t3, t3, 8
    addi    t4, t4, 8
    bltu    t4, t5, .Levac_loop

    /* Install forwarding pointer in from-space word 0 */
    ori     t6, s1, ITTY_TAG_FWD
    sw      t6, 0(t0)

    ori     a0, s1, ITTY_TAG_OBJ    /* return new tagged ptr */
    mv      s1, t5                  /* advance to_alloc */
.Levac_done:
    ret
.size _itty_gc_evacuate, . - _itty_gc_evacuate


/* ----------------------------------------------------------------------------
 * itty_gc_collect(a0 = ctx)
 *   Cheney semi-space copying collection. Evacuates internal scratch0..3,
 *   roots_ptr[0..roots_count-1], [vstack_base, vstack_ptr), and saved_env in
 *   [cstack_base, cstack_ptr); linearly scans to-space; swaps semi-spaces.
 * ---------------------------------------------------------------------------- */
.global itty_gc_collect
.type   itty_gc_collect, @function
itty_gc_collect:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    sw      s4,  8(sp)

    mv      s0, a0
    lw      s1, ITTY_GC_OFF_TO_BASE(s0)     /* s1 = to_alloc */

    /* 1. Evacuate internal scratch0..3 */
    addi    s2, s0, ITTY_GC_OFF_SCRATCH0
    addi    s3, s0, ITTY_GC_CTX_SIZE
.Lgcc_scratch:
    lw      a0, 0(s2)
    call    _itty_gc_evacuate
    sw      a0, 0(s2)
    addi    s2, s2, 4
    bltu    s2, s3, .Lgcc_scratch

    /* 2. Evacuate external fixed root block */
    lw      s2, ITTY_GC_OFF_ROOTS_PTR(s0)
    beqz    s2, .Lgcc_vstack
    lw      t0, ITTY_GC_OFF_ROOTS_COUNT(s0)
    beqz    t0, .Lgcc_vstack
    slli    t0, t0, 2
    add     s3, s2, t0
.Lgcc_roots:
    lw      a0, 0(s2)
    call    _itty_gc_evacuate
    sw      a0, 0(s2)
    addi    s2, s2, 4
    bltu    s2, s3, .Lgcc_roots

    /* 3. Evacuate active value stack [vstack_base, vstack_ptr) */
.Lgcc_vstack:
    lw      s2, ITTY_GC_OFF_VSTACK_BASE(s0)
    beqz    s2, .Lgcc_cstack
    lw      s3, ITTY_GC_OFF_VSTACK_PTR(s0)
    bgeu    s2, s3, .Lgcc_cstack
.Lgcc_vs_loop:
    lw      a0, 0(s2)
    call    _itty_gc_evacuate
    sw      a0, 0(s2)
    addi    s2, s2, 4
    bltu    s2, s3, .Lgcc_vs_loop

    /* 4. Evacuate saved_env in active call stack frames [cstack_base, cstack_ptr) */
.Lgcc_cstack:
    lw      s2, ITTY_GC_OFF_CSTACK_BASE(s0)
    beqz    s2, .Lgcc_scan_init
    lw      s3, ITTY_GC_OFF_CSTACK_PTR(s0)
    bgeu    s2, s3, .Lgcc_scan_init
.Lgcc_cs_loop:
    lw      a0, ITTY_CFRAME_OFF_ENV(s2)
    call    _itty_gc_evacuate
    sw      a0, ITTY_CFRAME_OFF_ENV(s2)
    addi    s2, s2, ITTY_CFRAME_SIZE
    bltu    s2, s3, .Lgcc_cs_loop

    /* 5. Linear Cheney scan over [to_base, to_alloc) */
.Lgcc_scan_init:
    lw      s2, ITTY_GC_OFF_TO_BASE(s0)     /* s2 = scan */
.Lgcc_scan_loop:
    bgeu    s2, s1, .Lgcc_swap
    lw      t0, 0(s2)                       /* header */
    srli    t1, t0, ITTY_HDR_CNT_SHIFT      /* count */
    andi    t2, t0, ITTY_HDR_TRACED
    bnez    t2, .Lgcc_scan_traced

    /* Raw object (P = 0): skip align8(4 + count) bytes */
    addi    t1, t1, 11
    andi    t1, t1, -8
    add     s2, s2, t1
    j       .Lgcc_scan_loop

.Lgcc_scan_traced:
    /* Traced object (P = 1): evacuate count words starting at scan + 4 */
    slli    t1, t1, 2
    addi    s3, s2, 4
    add     s4, s3, t1                      /* p_end = scan + 4 + 4*count */
    bgeu    s3, s4, .Lgcc_scan_traced_done
.Lgcc_traced_loop:
    lw      a0, 0(s3)
    call    _itty_gc_evacuate
    sw      a0, 0(s3)
    addi    s3, s3, 4
    bltu    s3, s4, .Lgcc_traced_loop
.Lgcc_scan_traced_done:
    addi    s2, s4, 7
    andi    s2, s2, -8                      /* scan = align8(p_end) */
    j       .Lgcc_scan_loop

    /* 6. Swap from-space and to-space; update alloc_ptr and gc_count */
.Lgcc_swap:
    lw      t0, ITTY_GC_OFF_FROM_BASE(s0)
    lw      t1, ITTY_GC_OFF_FROM_LIMIT(s0)
    lw      t2, ITTY_GC_OFF_TO_BASE(s0)
    lw      t3, ITTY_GC_OFF_TO_LIMIT(s0)
    sw      t2, ITTY_GC_OFF_FROM_BASE(s0)
    sw      t3, ITTY_GC_OFF_FROM_LIMIT(s0)
    sw      t0, ITTY_GC_OFF_TO_BASE(s0)
    sw      t1, ITTY_GC_OFF_TO_LIMIT(s0)
    sw      s1, ITTY_GC_OFF_ALLOC_PTR(s0)

    lw      t0, ITTY_GC_OFF_GC_COUNT(s0)
    addi    t0, t0, 1
    sw      t0, ITTY_GC_OFF_GC_COUNT(s0)

    lw      s4,  8(sp)
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size itty_gc_collect, . - itty_gc_collect


/* ----------------------------------------------------------------------------
 * itty_alloc_obj(a0 = ctx, a1 = hdr_word, a2 = aligned_size)
 *   -> (a0 = tagged_obj, a1 = ITTY_ERR_OK | ITTY_ERR_RESOURCE)
 *   Bump-allocates `aligned_size` bytes (must be >= 8 and 8-byte aligned),
 *   writes `hdr_word`, and zeroes the payload words. Collects once on
 *   exhaustion; returns ITTY_ERR_RESOURCE if still insufficient.
 * ---------------------------------------------------------------------------- */
.section .text.itty_alloc_obj, "ax", @progbits
.global itty_alloc_obj
.type   itty_alloc_obj, @function
itty_alloc_obj:
    lw      t0, ITTY_GC_OFF_ALLOC_PTR(a0)
    lw      t1, ITTY_GC_OFF_FROM_LIMIT(a0)
    sub     t2, t1, t0                      /* avail */
    bgeu    t2, a2, .Lao_bump

    /* Slow path: collect and retry once */
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    sw      s2,  0(sp)
    mv      s0, a0
    mv      s1, a1
    mv      s2, a2

    call    itty_gc_collect

    mv      a0, s0
    mv      a1, s1
    mv      a2, s2
    lw      s2,  0(sp)
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16

    lw      t0, ITTY_GC_OFF_ALLOC_PTR(a0)
    lw      t1, ITTY_GC_OFF_FROM_LIMIT(a0)
    sub     t2, t1, t0
    bltu    t2, a2, .Lao_oom

.Lao_bump:
    add     t1, t0, a2
    sw      t1, ITTY_GC_OFF_ALLOC_PTR(a0)
    sw      a1, 0(t0)                       /* write header */

    /* Zero payload [t0 + 4, t1) */
    addi    t2, t0, 4
.Lao_zero:
    sw      zero, 0(t2)
    addi    t2, t2, 4
    bltu    t2, t1, .Lao_zero

    ori     a0, t0, ITTY_TAG_OBJ
    li      a1, ITTY_ERR_OK
    ret

.Lao_oom:
    li      a0, 0
    li      a1, ITTY_ERR_RESOURCE
    ret
.size itty_alloc_obj, . - itty_alloc_obj


/* ----------------------------------------------------------------------------
 * itty_str_new(a0 = ctx, a1 = len_raw, a2 = fill_byte)
 *   -> (a0 = str_val, a1 = ITTY_ERR_OK | ITTY_ERR_DOMAIN | ITTY_ERR_RESOURCE)
 * ---------------------------------------------------------------------------- */
.section .text.itty_str_new, "ax", @progbits
.global itty_str_new
.type   itty_str_new, @function
itty_str_new:
    bltz    a1, .Lsn_domain
    li      t0, ITTY_RAWBUF_MAX_CAP
    bgtu    a1, t0, .Lsn_oom

    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    mv      s0, a0                          /* ctx */
    mv      s1, a1                          /* len_raw */
    andi    s2, a2, 0xFF                    /* fill_byte */

    /* Allocate 16-byte Str header object */
    li      a1, ITTY_HDR_STR_2W
    li      a2, ITTY_STR_SIZE
    call    itty_alloc_obj
    bnez    a1, .Lsn_fail

    /* Initialize empty first so Str is GC-valid immediately */
    li      t0, ITTY_VAL_EMPTY_BUF
    sw      t0, ITTY_STR_OFF_BUF(a0)
    sw      zero, ITTY_STR_OFF_LEN(a0)
    beqz    s1, .Lsn_ok

    /* Root Str in scratch0 while allocating RawBuf */
    sw      a0, ITTY_GC_OFF_SCRATCH0(s0)

    mv      a0, s0
    slli    a1, s1, ITTY_HDR_CNT_SHIFT
    ori     a1, a1, ITTY_HDR_RAWBUF
    addi    a2, s1, 11
    andi    a2, a2, -8
    call    itty_alloc_obj
    bnez    a1, .Lsn_fail_clear

    /* Fill RawBuf with fill_byte */
    addi    t0, a0, ITTY_RAWBUF_OFF_DATA
    add     t1, t0, s1
.Lsn_fill:
    sb      s2, 0(t0)
    addi    t0, t0, 1
    bltu    t0, t1, .Lsn_fill

    /* Reload possibly-moved Str from scratch0 and attach RawBuf */
    lw      t2, ITTY_GC_OFF_SCRATCH0(s0)
    sw      zero, ITTY_GC_OFF_SCRATCH0(s0)
    sw      a0, ITTY_STR_OFF_BUF(t2)
    slli    t3, s1, 1
    sw      t3, ITTY_STR_OFF_LEN(t2)
    mv      a0, t2
.Lsn_ok:
    li      a1, ITTY_ERR_OK
    j       .Lsn_ret

.Lsn_fail_clear:
    sw      zero, ITTY_GC_OFF_SCRATCH0(s0)
.Lsn_fail:
    li      a0, 0
.Lsn_ret:
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret

.Lsn_domain:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.Lsn_oom:
    li      a0, 0
    li      a1, ITTY_ERR_RESOURCE
    ret
.size itty_str_new, . - itty_str_new


/* ----------------------------------------------------------------------------
 * itty_str_push(a0 = ctx, a1 = str_val, a2 = byte_raw)
 *   -> (a0 = updated str_val, a1 = ITTY_ERR_OK | ITTY_ERR_RESOURCE)
 * ---------------------------------------------------------------------------- */
.section .text.itty_str_push, "ax", @progbits
.global itty_str_push
.type   itty_str_push, @function
itty_str_push:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    mv      s0, a0                          /* ctx */
    sw      a1, ITTY_GC_OFF_SCRATCH0(s0)    /* root str_val */
    andi    s2, a2, 0xFF                    /* byte */

    lw      s1, ITTY_STR_OFF_LEN(a1)
    srli    s1, s1, 1                       /* len_raw */
    lw      t0, ITTY_STR_OFF_BUF(a1)
    li      t1, ITTY_VAL_EMPTY_BUF
    li      t2, 0                           /* cap = 0 */
    beq     t0, t1, .Lsp_check_cap
    lw      t2, ITTY_OBJ_OFF_HDR(t0)
    srli    t2, t2, ITTY_HDR_CNT_SHIFT      /* cap */

.Lsp_check_cap:
    bltu    s1, t2, .Lsp_store

    /* Grow: new_cap = (cap == 0) ? ITTY_STR_INIT_CAP : cap * 2 */
    li      t3, ITTY_STR_INIT_CAP
    beqz    t2, .Lsp_alloc_buf
    slli    t3, t2, 1
    li      t4, ITTY_RAWBUF_MAX_CAP
    bgtu    t3, t4, .Lsp_oom

.Lsp_alloc_buf:
    mv      a0, s0
    slli    a1, t3, ITTY_HDR_CNT_SHIFT
    ori     a1, a1, ITTY_HDR_RAWBUF
    addi    a2, t3, 11
    andi    a2, a2, -8
    call    itty_alloc_obj
    bnez    a1, .Lsp_fail

    /* Reload Str (may have moved during GC) & copy old bytes */
    lw      t4, ITTY_GC_OFF_SCRATCH0(s0)
    lw      t0, ITTY_STR_OFF_BUF(t4)
    beqz    s1, .Lsp_attach
    addi    t1, t0, ITTY_RAWBUF_OFF_DATA    /* src */
    addi    t2, a0, ITTY_RAWBUF_OFF_DATA    /* dst */
    add     t3, t1, s1                      /* src_end */
.Lsp_copy:
    lbu     t5, 0(t1)
    sb      t5, 0(t2)
    addi    t1, t1, 1
    addi    t2, t2, 1
    bltu    t1, t3, .Lsp_copy

.Lsp_attach:
    sw      a0, ITTY_STR_OFF_BUF(t4)

.Lsp_store:
    lw      a0, ITTY_GC_OFF_SCRATCH0(s0)
    sw      zero, ITTY_GC_OFF_SCRATCH0(s0)
    lw      t0, ITTY_STR_OFF_BUF(a0)
    addi    t0, t0, ITTY_RAWBUF_OFF_DATA
    add     t0, t0, s1
    sb      s2, 0(t0)
    addi    s1, s1, 1
    slli    s1, s1, 1
    sw      s1, ITTY_STR_OFF_LEN(a0)
    li      a1, ITTY_ERR_OK
    j       .Lsp_ret

.Lsp_oom:
    li      a1, ITTY_ERR_RESOURCE
.Lsp_fail:
    sw      zero, ITTY_GC_OFF_SCRATCH0(s0)
    li      a0, 0
.Lsp_ret:
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size itty_str_push, . - itty_str_push


/* ----------------------------------------------------------------------------
 * itty_str_pop(a0 = str_val) -> (a0 = byte_fixnum, a1 = ITTY_ERR_OK | ERR_DOMAIN)
 * ---------------------------------------------------------------------------- */
.section .text.itty_str_pop, "ax", @progbits
.global itty_str_pop
.type   itty_str_pop, @function
itty_str_pop:
    lw      t0, ITTY_STR_OFF_LEN(a0)
    beqz    t0, .Lspo_empty
    srli    t0, t0, 1
    addi    t0, t0, -1                      /* new_len */
    lw      t1, ITTY_STR_OFF_BUF(a0)
    addi    t1, t1, ITTY_RAWBUF_OFF_DATA
    add     t1, t1, t0
    lbu     t2, 0(t1)
    slli    t0, t0, 1
    sw      t0, ITTY_STR_OFF_LEN(a0)
    slli    a0, t2, 1
    li      a1, ITTY_ERR_OK
    ret
.Lspo_empty:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.size itty_str_pop, . - itty_str_pop


/* ----------------------------------------------------------------------------
 * itty_vec_new(a0 = ctx, a1 = init_cap_raw)
 *   -> (a0 = vec_val, a1 = ITTY_ERR_OK | ITTY_ERR_RESOURCE)
 * ---------------------------------------------------------------------------- */
.section .text.itty_vec_new, "ax", @progbits
.global itty_vec_new
.type   itty_vec_new, @function
itty_vec_new:
    li      t0, ITTY_VALBUF_MAX_CAP
    bgtu    a1, t0, .Lvn_oom

    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    mv      s0, a0                          /* ctx */
    mv      s1, a1                          /* init_cap */

    li      a1, ITTY_HDR_VEC_2W
    li      a2, ITTY_VEC_SIZE
    call    itty_alloc_obj
    bnez    a1, .Lvn_fail

    li      t0, ITTY_VAL_EMPTY_BUF
    sw      t0, ITTY_VEC_OFF_BUF(a0)
    sw      zero, ITTY_VEC_OFF_LEN(a0)
    la      t0, _itty_next_obj_id
    lw      t1, 0(t0)
    addi    t2, t1, 1
    sw      t2, 0(t0)
    sw      t1, ITTY_VEC_OFF_ID(a0)
    beqz    s1, .Lvn_ok

    sw      a0, ITTY_GC_OFF_SCRATCH0(s0)
    mv      a0, s0
    slli    a1, s1, ITTY_HDR_CNT_SHIFT
    ori     a1, a1, ITTY_HDR_VALBUF
    slli    a2, s1, 2
    addi    a2, a2, 11
    andi    a2, a2, -8
    call    itty_alloc_obj
    bnez    a1, .Lvn_fail_clear

    lw      t1, ITTY_GC_OFF_SCRATCH0(s0)
    sw      zero, ITTY_GC_OFF_SCRATCH0(s0)
    sw      a0, ITTY_VEC_OFF_BUF(t1)
    mv      a0, t1
.Lvn_ok:
    li      a1, ITTY_ERR_OK
    j       .Lvn_ret

.Lvn_fail_clear:
    sw      zero, ITTY_GC_OFF_SCRATCH0(s0)
.Lvn_fail:
    li      a0, 0
.Lvn_ret:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret

.Lvn_oom:
    li      a0, 0
    li      a1, ITTY_ERR_RESOURCE
    ret
.size itty_vec_new, . - itty_vec_new


/* ----------------------------------------------------------------------------
 * itty_vec_push(a0 = ctx, a1 = vec_val, a2 = elem_val)
 *   -> (a0 = updated vec_val, a1 = ITTY_ERR_OK | ITTY_ERR_RESOURCE)
 * ---------------------------------------------------------------------------- */
.section .text.itty_vec_push, "ax", @progbits
.global itty_vec_push
.type   itty_vec_push, @function
itty_vec_push:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    mv      s0, a0                          /* ctx */
    sw      a1, ITTY_GC_OFF_SCRATCH0(s0)    /* root vec_val */
    sw      a2, ITTY_GC_OFF_SCRATCH1(s0)    /* root elem_val */

    lw      s1, ITTY_VEC_OFF_LEN(a1)
    srli    s1, s1, 1                       /* len_raw */
    lw      t0, ITTY_VEC_OFF_BUF(a1)
    li      t1, ITTY_VAL_EMPTY_BUF
    li      t2, 0                           /* cap = 0 */
    beq     t0, t1, .Lvp_check_cap
    lw      t2, ITTY_OBJ_OFF_HDR(t0)
    srli    t2, t2, ITTY_HDR_CNT_SHIFT      /* cap */

.Lvp_check_cap:
    bltu    s1, t2, .Lvp_store

    /* Grow: new_cap = (cap == 0) ? ITTY_VEC_INIT_CAP : cap * 2 */
    li      t3, ITTY_VEC_INIT_CAP
    beqz    t2, .Lvp_alloc_buf
    slli    t3, t2, 1
    li      t4, ITTY_VALBUF_MAX_CAP
    bgtu    t3, t4, .Lvp_oom

.Lvp_alloc_buf:
    mv      a0, s0
    slli    a1, t3, ITTY_HDR_CNT_SHIFT
    ori     a1, a1, ITTY_HDR_VALBUF
    slli    a2, t3, 2
    addi    a2, a2, 11
    andi    a2, a2, -8
    call    itty_alloc_obj
    bnez    a1, .Lvp_fail

    /* Reload Vec & copy old elements */
    lw      t4, ITTY_GC_OFF_SCRATCH0(s0)
    lw      t0, ITTY_VEC_OFF_BUF(t4)
    beqz    s1, .Lvp_attach
    addi    t1, t0, ITTY_VALBUF_OFF_DATA    /* src */
    addi    t2, a0, ITTY_VALBUF_OFF_DATA    /* dst */
    slli    t3, s1, 2
    add     t3, t1, t3                      /* src_end */
.Lvp_copy:
    lw      t5, 0(t1)
    sw      t5, 0(t2)
    addi    t1, t1, 4
    addi    t2, t2, 4
    bltu    t1, t3, .Lvp_copy

.Lvp_attach:
    sw      a0, ITTY_VEC_OFF_BUF(t4)

.Lvp_store:
    lw      a0, ITTY_GC_OFF_SCRATCH0(s0)
    lw      t5, ITTY_GC_OFF_SCRATCH1(s0)
    sw      zero, ITTY_GC_OFF_SCRATCH0(s0)
    sw      zero, ITTY_GC_OFF_SCRATCH1(s0)

    lw      t0, ITTY_VEC_OFF_BUF(a0)
    addi    t0, t0, ITTY_VALBUF_OFF_DATA
    slli    t1, s1, 2
    add     t0, t0, t1
    sw      t5, 0(t0)

    addi    s1, s1, 1
    slli    s1, s1, 1
    sw      s1, ITTY_VEC_OFF_LEN(a0)
    li      a1, ITTY_ERR_OK
    j       .Lvp_ret

.Lvp_oom:
    li      a1, ITTY_ERR_RESOURCE
.Lvp_fail:
    sw      zero, ITTY_GC_OFF_SCRATCH0(s0)
    sw      zero, ITTY_GC_OFF_SCRATCH1(s0)
    li      a0, 0
.Lvp_ret:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size itty_vec_push, . - itty_vec_push


/* ----------------------------------------------------------------------------
 * itty_vec_pop(a0 = vec_val) -> (a0 = elem_val, a1 = ITTY_ERR_OK | ERR_DOMAIN)
 *   Zeroes vacated ValBuf slot so GC does not retain dead references.
 * ---------------------------------------------------------------------------- */
.section .text.itty_vec_pop, "ax", @progbits
.global itty_vec_pop
.type   itty_vec_pop, @function
itty_vec_pop:
    lw      t0, ITTY_VEC_OFF_LEN(a0)
    beqz    t0, .Lvpo_empty
    srli    t0, t0, 1
    addi    t0, t0, -1                      /* new_len */
    lw      t1, ITTY_VEC_OFF_BUF(a0)
    addi    t1, t1, ITTY_VALBUF_OFF_DATA
    slli    t2, t0, 2
    add     t1, t1, t2
    lw      t3, 0(t1)
    sw      zero, 0(t1)                     /* clear dead ref */
    slli    t0, t0, 1
    sw      t0, ITTY_VEC_OFF_LEN(a0)
    mv      a0, t3
    li      a1, ITTY_ERR_OK
    ret
.Lvpo_empty:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.size itty_vec_pop, . - itty_vec_pop


/* ----------------------------------------------------------------------------
 * itty_str_reserve(a0 = ctx, a1 = str_val, a2 = cap_raw)
 *   -> (a0 = updated str_val, a1 = ITTY_ERR_OK | ERR_DOMAIN | ERR_RESOURCE)
 *   Ensures RawBuf capacity >= cap_raw without modifying length or bytes.
 * ---------------------------------------------------------------------------- */
.section .text.itty_str_reserve, "ax", @progbits
.global itty_str_reserve
.type   itty_str_reserve, @function
itty_str_reserve:
    bltz    a2, .Lsr_domain
    li      t0, ITTY_RAWBUF_MAX_CAP
    bgtu    a2, t0, .Lsr_oom

    lw      t0, ITTY_STR_OFF_BUF(a1)
    li      t1, ITTY_VAL_EMPTY_BUF
    li      t2, 0
    beq     t0, t1, .Lsr_chk
    lw      t2, ITTY_OBJ_OFF_HDR(t0)
    srli    t2, t2, ITTY_HDR_CNT_SHIFT      /* current cap */
.Lsr_chk:
    bleu    a2, t2, .Lsr_noop

    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    mv      s0, a0                          /* ctx */
    sw      a1, ITTY_GC_OFF_SCRATCH0(s0)    /* root str_val */
    lw      s1, ITTY_STR_OFF_LEN(a1)
    srli    s1, s1, 1                       /* len_raw */

    mv      t3, a2                          /* new_cap */
    mv      a0, s0
    slli    a1, t3, ITTY_HDR_CNT_SHIFT
    ori     a1, a1, ITTY_HDR_RAWBUF
    addi    a2, t3, 11
    andi    a2, a2, -8
    call    itty_alloc_obj
    bnez    a1, .Lsr_fail

    lw      t4, ITTY_GC_OFF_SCRATCH0(s0)
    sw      zero, ITTY_GC_OFF_SCRATCH0(s0)
    lw      t0, ITTY_STR_OFF_BUF(t4)
    beqz    s1, .Lsr_attach
    addi    t1, t0, ITTY_RAWBUF_OFF_DATA
    addi    t2, a0, ITTY_RAWBUF_OFF_DATA
    add     t3, t1, s1
.Lsr_copy:
    lbu     t5, 0(t1)
    sb      t5, 0(t2)
    addi    t1, t1, 1
    addi    t2, t2, 1
    bltu    t1, t3, .Lsr_copy
.Lsr_attach:
    sw      a0, ITTY_STR_OFF_BUF(t4)
    mv      a0, t4
    li      a1, ITTY_ERR_OK
    j       .Lsr_ret

.Lsr_fail:
    sw      zero, ITTY_GC_OFF_SCRATCH0(s0)
    li      a0, 0
.Lsr_ret:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret

.Lsr_noop:
    mv      a0, a1
    li      a1, ITTY_ERR_OK
    ret
.Lsr_domain:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.Lsr_oom:
    li      a0, 0
    li      a1, ITTY_ERR_RESOURCE
    ret
.size itty_str_reserve, . - itty_str_reserve


/* ----------------------------------------------------------------------------
 * itty_vec_reserve(a0 = ctx, a1 = vec_val, a2 = cap_raw)
 *   -> (a0 = updated vec_val, a1 = ITTY_ERR_OK | ERR_DOMAIN | ERR_RESOURCE)
 *   Ensures ValBuf capacity >= cap_raw without modifying length or elements.
 * ---------------------------------------------------------------------------- */
.section .text.itty_vec_reserve, "ax", @progbits
.global itty_vec_reserve
.type   itty_vec_reserve, @function
itty_vec_reserve:
    bltz    a2, .Lvr_domain
    li      t0, ITTY_VALBUF_MAX_CAP
    bgtu    a2, t0, .Lvr_oom

    lw      t0, ITTY_VEC_OFF_BUF(a1)
    li      t1, ITTY_VAL_EMPTY_BUF
    li      t2, 0
    beq     t0, t1, .Lvr_chk
    lw      t2, ITTY_OBJ_OFF_HDR(t0)
    srli    t2, t2, ITTY_HDR_CNT_SHIFT      /* current cap */
.Lvr_chk:
    bleu    a2, t2, .Lvr_noop

    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    mv      s0, a0                          /* ctx */
    sw      a1, ITTY_GC_OFF_SCRATCH0(s0)    /* root vec_val */
    lw      s1, ITTY_VEC_OFF_LEN(a1)
    srli    s1, s1, 1                       /* len_raw */

    mv      t3, a2                          /* new_cap */
    mv      a0, s0
    slli    a1, t3, ITTY_HDR_CNT_SHIFT
    ori     a1, a1, ITTY_HDR_VALBUF
    slli    a2, t3, 2
    addi    a2, a2, 11
    andi    a2, a2, -8
    call    itty_alloc_obj
    bnez    a1, .Lvr_fail

    lw      t4, ITTY_GC_OFF_SCRATCH0(s0)
    sw      zero, ITTY_GC_OFF_SCRATCH0(s0)
    lw      t0, ITTY_VEC_OFF_BUF(t4)
    beqz    s1, .Lvr_attach
    addi    t1, t0, ITTY_VALBUF_OFF_DATA
    addi    t2, a0, ITTY_VALBUF_OFF_DATA
    slli    t3, s1, 2
    add     t3, t1, t3
.Lvr_copy:
    lw      t5, 0(t1)
    sw      t5, 0(t2)
    addi    t1, t1, 4
    addi    t2, t2, 4
    bltu    t1, t3, .Lvr_copy
.Lvr_attach:
    sw      a0, ITTY_VEC_OFF_BUF(t4)
    mv      a0, t4
    li      a1, ITTY_ERR_OK
    j       .Lvr_ret

.Lvr_fail:
    sw      zero, ITTY_GC_OFF_SCRATCH0(s0)
    li      a0, 0
.Lvr_ret:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret

.Lvr_noop:
    mv      a0, a1
    li      a1, ITTY_ERR_OK
    ret
.Lvr_domain:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.Lvr_oom:
    li      a0, 0
    li      a1, ITTY_ERR_RESOURCE
    ret
.size itty_vec_reserve, . - itty_vec_reserve


/* ----------------------------------------------------------------------------
 * itty_vec_clear(a0 = vec_val)
 *   Zeroes active slots [0..len-1] for GC safety and sets len = 0 (retains cap).
 * ---------------------------------------------------------------------------- */
.section .text.itty_vec_clear, "ax", @progbits
.global itty_vec_clear
.type   itty_vec_clear, @function
itty_vec_clear:
    lw      t0, ITTY_VEC_OFF_LEN(a0)
    beqz    t0, .Lvc_done
    srli    t0, t0, 1                       /* len_raw */
    lw      t1, ITTY_VEC_OFF_BUF(a0)
    addi    t1, t1, ITTY_VALBUF_OFF_DATA
    slli    t0, t0, 2
    add     t2, t1, t0
.Lvc_zero:
    sw      zero, 0(t1)
    addi    t1, t1, 4
    bltu    t1, t2, .Lvc_zero
    sw      zero, ITTY_VEC_OFF_LEN(a0)
.Lvc_done:
    ret
.size itty_vec_clear, . - itty_vec_clear
