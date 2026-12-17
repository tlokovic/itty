/*
 * ============================================================================
 * Itty Oasis32 Bindings — 2D Framebuffer Drawing Module (`itty_mod_draw.S`)
 * ============================================================================
 * Thin PIC `.imod` wrapper over `Oasis32/lib/draw` (`oasis32_draw`), targeting
 * Layer 1 (`VIDEO_FRAMEBUF_BASE`, 640x480 1bpp) with 8x8 glyph patterns from
 * `VIDEO_FONT_RAM_BASE`.
 *
 * Exports (all zero-allocation, zero `.bss`, zero `state_size`):
 *   0: pixel(x, y, on)                             -> null
 *   1: get_pixel(x, y)                             -> bool
 *   2: line(x1, y1, x2, y2, width, pattern_glyph)  -> null
 *   3: rectfill(x, y, w, h, pattern_glyph)         -> null
 *   4: trifill(x1, y1, x2, y2, x3, y3, pattern)    -> null
 *
 * Reference: oasis32/helpfiles/itty-draw.txt, Oasis32/lib/draw/include/draw.h
 * ============================================================================
 */

#include "abi/memory_map.h"
#include "draw.h"
#include "itty_vm.h"

.section .imod_hdr, "a", @progbits
.balign 4
.global _imod_hdr
_imod_hdr:
    .word   IMOD_MAGIC
    .half   ITTY_MOD_DRAW
    .half   5
    .word   _imod_total_size
    .word   0                       /* init_off */
    .word   0                       /* state_size */
    .word   itty_bi_draw_pixel - _imod_base
    .word   itty_bi_draw_get_pixel - _imod_base
    .word   itty_bi_draw_line - _imod_base
    .word   itty_bi_draw_rectfill - _imod_base
    .word   itty_bi_draw_trifill - _imod_base

.section .rodata._draw_ctx, "a", @progbits
.balign 4
_draw_ctx:
    .word   VIDEO_FRAMEBUF_BASE
    .word   VIDEO_FONT_RAM_BASE

/* ----------------------------------------------------------------------------
 * Internal leaf validators:
 *   _draw_coord(a0 = val)            -> (a0 = raw_i32 in [-16384..16383], a1 = err)
 *   _draw_dim(a0 = val, a1 = min)    -> (a0 = raw_i32 in [min..16383], a1 = err)
 *   _draw_pat(a0 = val)              -> (a0 = raw_u8  in [0..255], a1 = err)
 *   _draw_bool(a0 = val)             -> (a0 = 0|1, a1 = err)
 * ---------------------------------------------------------------------------- */
.section .text._draw_validators, "ax", @progbits

.type   _draw_coord, @function
_draw_coord:
    andi    t0, a0, 1
    bnez    t0, .Ldv_type
    srai    a0, a0, 1
    li      t0, DRAW_COORD_MIN
    sub     t1, a0, t0
    li      t2, (DRAW_COORD_MAX - DRAW_COORD_MIN)
    bgtu    t1, t2, .Ldv_dom
    li      a1, ITTY_ERR_OK
    ret
.size _draw_coord, . - _draw_coord

.type   _draw_dim, @function
_draw_dim:
    andi    t0, a0, 1
    bnez    t0, .Ldv_type
    srai    a0, a0, 1
    blt     a0, a1, .Ldv_dom
    li      t0, DRAW_COORD_MAX
    bgt     a0, t0, .Ldv_dom
    li      a1, ITTY_ERR_OK
    ret
.size _draw_dim, . - _draw_dim

.type   _draw_pat, @function
_draw_pat:
    andi    t0, a0, 1
    bnez    t0, .Ldv_type
    srai    a0, a0, 1
    li      t0, 255
    bgtu    a0, t0, .Ldv_dom
    li      a1, ITTY_ERR_OK
    ret
.size _draw_pat, . - _draw_pat

.type   _draw_bool, @function
_draw_bool:
    li      t0, ITTY_VAL_FALSE
    beq     a0, t0, .Ldv_bfalse
    li      t0, ITTY_VAL_TRUE
    beq     a0, t0, .Ldv_btrue
.Ldv_type:
    li      a0, 0
    li      a1, ITTY_ERR_TYPE
    ret
.Ldv_dom:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.Ldv_bfalse:
    li      a0, 0
    li      a1, ITTY_ERR_OK
    ret
.Ldv_btrue:
    li      a0, 1
    li      a1, ITTY_ERR_OK
    ret
.size _draw_bool, . - _draw_bool


/* ----------------------------------------------------------------------------
 * 0: pixel(x, y, on) -> null
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_draw_pixel, "ax", @progbits
.global itty_bi_draw_pixel
.type   itty_bi_draw_pixel, @function
itty_bi_draw_pixel:
    li      t0, 3
    bne     a3, t0, .Lpx_call

    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    mv      s0, a2                  /* args */

    lw      a0, 0(s0)
    call    _draw_coord
    bnez    a1, .Lpx_err
    mv      s1, a0                  /* x */

    lw      a0, 4(s0)
    call    _draw_coord
    bnez    a1, .Lpx_err
    mv      s2, a0                  /* y */

    lw      a0, 8(s0)
    call    _draw_bool
    bnez    a1, .Lpx_err
    mv      a3, a0                  /* on */

    la      a0, _draw_ctx
    mv      a1, s1
    mv      a2, s2
    call    draw_pixel

    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    j       .Lpx_ret
.Lpx_err:
    li      a0, 0
.Lpx_ret:
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.Lpx_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.size itty_bi_draw_pixel, . - itty_bi_draw_pixel


/* ----------------------------------------------------------------------------
 * 1: get_pixel(x, y) -> bool
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_draw_get_pixel, "ax", @progbits
.global itty_bi_draw_get_pixel
.type   itty_bi_draw_get_pixel, @function
itty_bi_draw_get_pixel:
    li      t0, 2
    bne     a3, t0, .Lgp_call

    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    mv      s0, a2                  /* args */

    lw      a0, 0(s0)
    call    _draw_coord
    bnez    a1, .Lgp_err
    mv      s1, a0                  /* x */

    lw      a0, 4(s0)
    call    _draw_coord
    bnez    a1, .Lgp_err
    mv      a2, a0                  /* y */

    la      a0, _draw_ctx
    mv      a1, s1
    call    draw_get_pixel          /* a0 = 0 | 1 */

    slli    a0, a0, 3
    addi    a0, a0, ITTY_VAL_FALSE
    li      a1, ITTY_ERR_OK
    j       .Lgp_ret
.Lgp_err:
    li      a0, 0
.Lgp_ret:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Lgp_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.size itty_bi_draw_get_pixel, . - itty_bi_draw_get_pixel


/* ----------------------------------------------------------------------------
 * 2: line(x1, y1, x2, y2, width, pattern_glyph) -> null
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_draw_line, "ax", @progbits
.global itty_bi_draw_line
.type   itty_bi_draw_line, @function
itty_bi_draw_line:
    li      t0, 6
    bne     a3, t0, .Lln_call

    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    sw      s4,  8(sp)
    sw      s5,  4(sp)
    mv      s0, a2                  /* args */

    lw      a0, 0(s0)
    call    _draw_coord
    bnez    a1, .Lln_err
    mv      s1, a0                  /* x1 */

    lw      a0, 4(s0)
    call    _draw_coord
    bnez    a1, .Lln_err
    mv      s2, a0                  /* y1 */

    lw      a0, 8(s0)
    call    _draw_coord
    bnez    a1, .Lln_err
    mv      s3, a0                  /* x2 */

    lw      a0, 12(s0)
    call    _draw_coord
    bnez    a1, .Lln_err
    mv      s4, a0                  /* y2 */

    lw      a0, 16(s0)
    li      a1, 1
    call    _draw_dim
    bnez    a1, .Lln_err
    mv      s5, a0                  /* width */

    lw      a0, 20(s0)
    call    _draw_pat
    bnez    a1, .Lln_err
    mv      a6, a0                  /* glyph */

    la      a0, _draw_ctx
    mv      a1, s1
    mv      a2, s2
    mv      a3, s3
    mv      a4, s4
    mv      a5, s5
    call    draw_line

    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    j       .Lln_ret
.Lln_err:
    li      a0, 0
.Lln_ret:
    lw      s5,  4(sp)
    lw      s4,  8(sp)
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.Lln_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.size itty_bi_draw_line, . - itty_bi_draw_line


/* ----------------------------------------------------------------------------
 * 3: rectfill(x, y, w, h, pattern_glyph) -> null
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_draw_rectfill, "ax", @progbits
.global itty_bi_draw_rectfill
.type   itty_bi_draw_rectfill, @function
itty_bi_draw_rectfill:
    li      t0, 5
    bne     a3, t0, .Lrf_call

    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    sw      s4,  8(sp)
    mv      s0, a2                  /* args */

    lw      a0, 0(s0)
    call    _draw_coord
    bnez    a1, .Lrf_err
    mv      s1, a0                  /* x */

    lw      a0, 4(s0)
    call    _draw_coord
    bnez    a1, .Lrf_err
    mv      s2, a0                  /* y */

    lw      a0, 8(s0)
    li      a1, 0
    call    _draw_dim
    bnez    a1, .Lrf_err
    mv      s3, a0                  /* w */

    lw      a0, 12(s0)
    li      a1, 0
    call    _draw_dim
    bnez    a1, .Lrf_err
    mv      s4, a0                  /* h */

    lw      a0, 16(s0)
    call    _draw_pat
    bnez    a1, .Lrf_err
    mv      a5, a0                  /* glyph */

    la      a0, _draw_ctx
    mv      a1, s1
    mv      a2, s2
    mv      a3, s3
    mv      a4, s4
    call    draw_rectfill

    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    j       .Lrf_ret
.Lrf_err:
    li      a0, 0
.Lrf_ret:
    lw      s4,  8(sp)
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.Lrf_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.size itty_bi_draw_rectfill, . - itty_bi_draw_rectfill


/* ----------------------------------------------------------------------------
 * 4: trifill(x1, y1, x2, y2, x3, y3, pattern_glyph) -> null
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_draw_trifill, "ax", @progbits
.global itty_bi_draw_trifill
.type   itty_bi_draw_trifill, @function
itty_bi_draw_trifill:
    li      t0, 7
    bne     a3, t0, .Ltf_call

    addi    sp, sp, -48
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)
    sw      s3, 28(sp)
    sw      s4, 24(sp)
    sw      s5, 20(sp)
    sw      s6, 16(sp)
    mv      s0, a2                  /* args */

    lw      a0, 0(s0)
    call    _draw_coord
    bnez    a1, .Ltf_err
    mv      s1, a0                  /* x1 */

    lw      a0, 4(s0)
    call    _draw_coord
    bnez    a1, .Ltf_err
    mv      s2, a0                  /* y1 */

    lw      a0, 8(s0)
    call    _draw_coord
    bnez    a1, .Ltf_err
    mv      s3, a0                  /* x2 */

    lw      a0, 12(s0)
    call    _draw_coord
    bnez    a1, .Ltf_err
    mv      s4, a0                  /* y2 */

    lw      a0, 16(s0)
    call    _draw_coord
    bnez    a1, .Ltf_err
    mv      s5, a0                  /* x3 */

    lw      a0, 20(s0)
    call    _draw_coord
    bnez    a1, .Ltf_err
    mv      s6, a0                  /* y3 */

    lw      a0, 24(s0)
    call    _draw_pat
    bnez    a1, .Ltf_err
    mv      a7, a0                  /* glyph */

    la      a0, _draw_ctx
    mv      a1, s1
    mv      a2, s2
    mv      a3, s3
    mv      a4, s4
    mv      a5, s5
    mv      a6, s6
    call    draw_trifill

    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    j       .Ltf_ret
.Ltf_err:
    li      a0, 0
.Ltf_ret:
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
.Ltf_call:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.size itty_bi_draw_trifill, . - itty_bi_draw_trifill
