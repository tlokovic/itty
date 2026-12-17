/*
 * ============================================================================
 * Itty Oasis32 Bindings — `gfx` Module (`itty_mod_gfx.S`)
 * ============================================================================
 * Zero-allocation display module covering all 4 composited layers + VSYNC
 * (`help video`, `help bios-video`, `help bios-text`).
 *
 * Every call validates all types, bounds, and reserved bits before writing so
 * no partial writes occur. ZERO `.bss` and ZERO `.data`.
 * ============================================================================
 */

#include "abi/memory_map.h"
#include "abi/devices.h"
#include "abi/bios_abi.h"
#include "itty_vm.h"

#define GFX_MASK30              0x3FFFFFFF
#define GFX_CTRL_VALID_MASK     0x1F
#define GFX_SPRITE_VALID_MASK   0x3F
#define GFX_FLAG_READ           1
#define GFX_FLAG_CHECK_ATTR     2

.section .imod_hdr, "a", @progbits
.balign 4
.global _imod_hdr
_imod_hdr:
    .word   IMOD_MAGIC
    .half   ITTY_MOD_VIDEO
    .half   37
    .word   _imod_total_size
    .word   0                       /* init_off */
    .word   0                       /* state_size */
    .word   itty_bi_gfx_frame_count - _imod_base
    .word   itty_bi_gfx_wait_vsync - _imod_base
    .word   itty_bi_gfx_get_ctrl - _imod_base
    .word   itty_bi_gfx_set_ctrl - _imod_base
    .word   itty_bi_gfx_fb_clear - _imod_base
    .word   itty_bi_gfx_fb_write_range - _imod_base
    .word   itty_bi_gfx_fb_read_range - _imod_base
    .word   itty_bi_gfx_fb_write_rect - _imod_base
    .word   itty_bi_gfx_fb_read_rect - _imod_base
    .word   itty_bi_gfx_text_write_range - _imod_base
    .word   itty_bi_gfx_text_read_range - _imod_base
    .word   itty_bi_gfx_text_write_rect - _imod_base
    .word   itty_bi_gfx_text_read_rect - _imod_base
    .word   itty_bi_gfx_attr_write_range - _imod_base
    .word   itty_bi_gfx_attr_read_range - _imod_base
    .word   itty_bi_gfx_attr_write_rect - _imod_base
    .word   itty_bi_gfx_attr_read_rect - _imod_base
    .word   itty_bi_gfx_font_write - _imod_base
    .word   itty_bi_gfx_font_read - _imod_base
    .word   itty_bi_gfx_font_reset - _imod_base
    .word   itty_bi_gfx_text_clear - _imod_base
    .word   itty_bi_gfx_text_putc - _imod_base
    .word   itty_bi_gfx_text_puts - _imod_base
    .word   itty_bi_gfx_text_set_cursor - _imod_base
    .word   itty_bi_gfx_text_cursor_col - _imod_base
    .word   itty_bi_gfx_text_cursor_row - _imod_base
    .word   itty_bi_gfx_text_set_cursor_state - _imod_base
    .word   itty_bi_gfx_text_scroll_up - _imod_base
    .word   itty_bi_gfx_text_scroll_down - _imod_base
    .word   itty_bi_gfx_text_set_attr - _imod_base
    .word   itty_bi_gfx_text_get_attr - _imod_base
    .word   itty_bi_gfx_sprite_set - _imod_base
    .word   itty_bi_gfx_sprite_move - _imod_base
    .word   itty_bi_gfx_sprite_disable - _imod_base
    .word   itty_bi_gfx_sprite_disable_all - _imod_base
    .word   itty_bi_gfx_sprite_pat_write - _imod_base
    .word   itty_bi_gfx_sprite_pat_read - _imod_base

/* ============================================================================
 * Shared Internal Helpers
 * ============================================================================ */

/* _gfx_is_str(a0 = val) -> a0 = 1 if Str else 0 (leaf) */
.section .text._gfx_is_str, "ax", @progbits
.type   _gfx_is_str, @function
_gfx_is_str:
    andi    t0, a0, ITTY_TAG_MASK
    li      t1, ITTY_TAG_OBJ
    bne     t0, t1, .Lgis_no
    lw      t0, ITTY_OBJ_OFF_HDR(a0)
    andi    t0, t0, ITTY_HDR_TYPE_MASK
    li      t1, ITTY_HDR_STR
    bne     t0, t1, .Lgis_no
    li      a0, 1
    ret
.Lgis_no:
    li      a0, 0
    ret
.size _gfx_is_str, . - _gfx_is_str


/* ----------------------------------------------------------------------------
 * _gfx_vram_range(a2 = args, a3 = argc, a4 = vram_base, a5 = vram_count,
 *                 a6 = elem_shift, a7 = flags) -> (a0 = null, a1 = err)
 *   args = (vram_idx, buf_str, buf_off, count)
 *   flags: bit 0 = is_read, bit 1 = check_attr (reject bytes with (b & ~1)!=0)
 * ---------------------------------------------------------------------------- */
.section .text._gfx_vram_range, "ax", @progbits
.type   _gfx_vram_range, @function
_gfx_vram_range:
    li      t0, 4
    bne     a3, t0, .Lgvr_call

    lw      t0,  0(a2)              /* vram_idx */
    lw      t1,  8(a2)              /* buf_off */
    lw      t2, 12(a2)              /* count */
    or      t3, t0, t1
    or      t3, t3, t2
    andi    t3, t3, 1
    bnez    t3, .Lgvr_type

    addi    sp, sp, -48
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)
    sw      s3, 28(sp)
    sw      s4, 24(sp)
    sw      s5, 20(sp)

    srai    s0, t0, 1               /* vram_idx */
    lw      s1,  4(a2)              /* buf_str */
    srai    s2, t1, 1               /* buf_off */
    srai    s3, t2, 1               /* count */
    mv      s4, a4                  /* vram_base */
    mv      s5, a7                  /* flags */

    mv      a0, s1
    call    _gfx_is_str
    beqz    a0, .Lgvr_type_sp

    /* Validate vram_idx >= 0, count >= 0, vram_idx + count <= vram_count */
    bltz    s0, .Lgvr_dom_sp
    bltz    s3, .Lgvr_dom_sp
    bltz    s2, .Lgvr_dom_sp
    bgtu    s0, a5, .Lgvr_dom_sp
    sub     t0, a5, s0
    bgtu    s3, t0, .Lgvr_dom_sp

    /* Byte offsets/lengths */
    sll     t0, s0, a6              /* vram_byte_off */
    sll     t1, s3, a6              /* byte_len */
    lw      t2, ITTY_STR_OFF_LEN(s1)
    srli    t2, t2, 1               /* buf_len */
    bgtu    s2, t2, .Lgvr_dom_sp
    sub     t3, t2, s2
    bgtu    t1, t3, .Lgvr_dom_sp

    beqz    t1, .Lgvr_ok

    add     t4, s4, t0              /* vram_ptr */
    lw      t5, ITTY_STR_OFF_BUF(s1)
    addi    t5, t5, ITTY_RAWBUF_OFF_DATA
    add     t5, t5, s2              /* buf_ptr */

    andi    t6, s5, GFX_FLAG_READ
    bnez    t6, .Lgvr_do_read

    /* Write to VRAM: optionally pre-validate all attr bytes */
    andi    t6, s5, GFX_FLAG_CHECK_ATTR
    beqz    t6, .Lgvr_do_write
    mv      t2, t5
    add     t3, t5, t1
.Lgvr_chk:
    lbu     t6, 0(t2)
    srli    t6, t6, 1
    bnez    t6, .Lgvr_dom_sp
    addi    t2, t2, 1
    bltu    t2, t3, .Lgvr_chk

.Lgvr_do_write:
    add     t3, t5, t1
.Lgvr_wloop:
    lbu     t6, 0(t5)
    sb      t6, 0(t4)
    addi    t5, t5, 1
    addi    t4, t4, 1
    bltu    t5, t3, .Lgvr_wloop
    j       .Lgvr_ok

.Lgvr_do_read:
    add     t3, t4, t1
.Lgvr_rloop:
    lbu     t6, 0(t4)
    sb      t6, 0(t5)
    addi    t4, t4, 1
    addi    t5, t5, 1
    bltu    t4, t3, .Lgvr_rloop

.Lgvr_ok:
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    j       .Lgvr_ret
.Lgvr_type_sp:
    li      a0, 0; li a1, ITTY_ERR_TYPE; j .Lgvr_ret
.Lgvr_dom_sp:
    li      a0, 0; li a1, ITTY_ERR_DOMAIN
.Lgvr_ret:
    lw      s5, 20(sp)
    lw      s4, 24(sp)
    lw      s3, 28(sp)
    lw      s2, 32(sp)
    lw      s1, 36(sp)
    lw      s0, 40(sp)
    lw      ra, 44(sp)
    addi    sp, sp, 48
    ret
.Lgvr_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lgvr_type:
    li a0, 0; li a1, ITTY_ERR_TYPE; ret
.size _gfx_vram_range, . - _gfx_vram_range


/* ----------------------------------------------------------------------------
 * _gfx_vram_rect(a2 = args, a3 = argc, a4 = vram_base, a5 = vram_cols,
 *                a6 = vram_rows, a7 = flags) -> (a0 = null, a1 = err)
 *   args = (x, y, buf_str, buf_off, stride, w, h)
 *   flags: bit 0 = is_read, bit 1 = check_attr
 * ---------------------------------------------------------------------------- */
.section .text._gfx_vram_rect, "ax", @progbits
.type   _gfx_vram_rect, @function
_gfx_vram_rect:
    li      t0, 7
    bne     a3, t0, .Lgvc_call

    lw      t0,  0(a2)              /* x */
    lw      t1,  4(a2)              /* y */
    lw      t2, 12(a2)              /* buf_off */
    lw      t3, 16(a2)              /* stride */
    lw      t4, 20(a2)              /* w */
    lw      t5, 24(a2)              /* h */
    or      t6, t0, t1
    or      t6, t6, t2
    or      t6, t6, t3
    or      t6, t6, t4
    or      t6, t6, t5
    andi    t6, t6, 1
    bnez    t6, .Lgvc_type

    addi    sp, sp, -64
    sw      ra, 60(sp)
    sw      s0, 56(sp)
    sw      s1, 52(sp)
    sw      s2, 48(sp)
    sw      s3, 44(sp)
    sw      s4, 40(sp)
    sw      s5, 36(sp)
    sw      s6, 32(sp)
    sw      s7, 28(sp)
    sw      s8, 24(sp)

    srai    s0, t0, 1               /* x */
    srai    s1, t1, 1               /* y */
    lw      s2,  8(a2)              /* buf_str */
    srai    s3, t2, 1               /* buf_off */
    srai    s4, t3, 1               /* stride */
    srai    s5, t4, 1               /* w */
    srai    s6, t5, 1               /* h */
    mv      s7, a4                  /* vram_base */
    mv      s8, a5                  /* vram_cols */
    sw      a7, 16(sp)              /* flags */

    mv      a0, s2
    call    _gfx_is_str
    beqz    a0, .Lgvc_type_sp

    /* Non-negative checks */
    or      t0, s0, s1
    or      t0, t0, s3
    or      t0, t0, s4
    or      t0, t0, s5
    or      t0, t0, s6
    bltz    t0, .Lgvc_dom_sp

    /* VRAM rect bounds */
    bgtu    s0, s8, .Lgvc_dom_sp
    sub     t0, s8, s0
    bgtu    s5, t0, .Lgvc_dom_sp
    bgtu    s1, a6, .Lgvc_dom_sp
    sub     t0, a6, s1
    bgtu    s6, t0, .Lgvc_dom_sp

    /* Buffer bounds */
    lw      t1, ITTY_STR_OFF_LEN(s2)
    srli    t1, t1, 1               /* buf_len */
    bgtu    s3, t1, .Lgvc_dom_sp
    beqz    s5, .Lgvc_ok
    beqz    s6, .Lgvc_ok

    /* Need buf_off + (h - 1) * stride + w <= buf_len (overflow-checked) */
    addi    t2, s6, -1              /* h - 1 */
    mulhu   t3, t2, s4
    bnez    t3, .Lgvc_dom_sp
    mul     t2, t2, s4              /* (h - 1) * stride */
    sub     t3, t1, s3              /* rem = buf_len - buf_off */
    bgtu    t2, t3, .Lgvc_dom_sp
    sub     t3, t3, t2
    bgtu    s5, t3, .Lgvc_dom_sp

    /* Compute starting pointers */
    mul     t0, s1, s8
    add     t0, t0, s0
    add     t0, s7, t0              /* vram_row_ptr */
    lw      t1, ITTY_STR_OFF_BUF(s2)
    addi    t1, t1, ITTY_RAWBUF_OFF_DATA
    add     t1, t1, s3              /* buf_row_ptr */

    lw      t2, 16(sp)              /* flags */
    andi    t3, t2, GFX_FLAG_READ
    bnez    t3, .Lgvc_do_read

    /* Pre-validate attr bytes if requested */
    andi    t3, t2, GFX_FLAG_CHECK_ATTR
    beqz    t3, .Lgvc_do_write
    mv      t3, t1                  /* scan row ptr */
    mv      t4, s6                  /* rows left */
.Lgvc_chk_row:
    mv      t5, t3
    add     t6, t3, s5
.Lgvc_chk_col:
    lbu     a0, 0(t5)
    srli    a0, a0, 1
    bnez    a0, .Lgvc_dom_sp
    addi    t5, t5, 1
    bltu    t5, t6, .Lgvc_chk_col
    add     t3, t3, s4
    addi    t4, t4, -1
    bnez    t4, .Lgvc_chk_row

.Lgvc_do_write:
    mv      t4, s6
.Lgvc_wrow:
    mv      t5, t1                  /* src */
    mv      t6, t0                  /* dst */
    add     a0, t1, s5
.Lgvc_wcol:
    lbu     a1, 0(t5)
    sb      a1, 0(t6)
    addi    t5, t5, 1
    addi    t6, t6, 1
    bltu    t5, a0, .Lgvc_wcol
    add     t0, t0, s8
    add     t1, t1, s4
    addi    t4, t4, -1
    bnez    t4, .Lgvc_wrow
    j       .Lgvc_ok

.Lgvc_do_read:
    mv      t4, s6
.Lgvc_rrow:
    mv      t5, t0                  /* src */
    mv      t6, t1                  /* dst */
    add     a0, t0, s5
.Lgvc_rcol:
    lbu     a1, 0(t5)
    sb      a1, 0(t6)
    addi    t5, t5, 1
    addi    t6, t6, 1
    bltu    t5, a0, .Lgvc_rcol
    add     t0, t0, s8
    add     t1, t1, s4
    addi    t4, t4, -1
    bnez    t4, .Lgvc_rrow

.Lgvc_ok:
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    j       .Lgvc_ret
.Lgvc_type_sp:
    li      a0, 0; li a1, ITTY_ERR_TYPE; j .Lgvc_ret
.Lgvc_dom_sp:
    li      a0, 0; li a1, ITTY_ERR_DOMAIN
.Lgvc_ret:
    lw      s8, 24(sp)
    lw      s7, 28(sp)
    lw      s6, 32(sp)
    lw      s5, 36(sp)
    lw      s4, 40(sp)
    lw      s3, 44(sp)
    lw      s2, 48(sp)
    lw      s1, 52(sp)
    lw      s0, 56(sp)
    lw      ra, 60(sp)
    addi    sp, sp, 64
    ret
.Lgvc_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lgvc_type:
    li a0, 0; li a1, ITTY_ERR_TYPE; ret
.size _gfx_vram_rect, . - _gfx_vram_rect


/* ============================================================================
 * VSYNC & Layer Control
 * ============================================================================ */

/* frame_count() -> int (30-bit masked) */
.section .text.itty_bi_gfx_frame_count, "ax", @progbits
.global itty_bi_gfx_frame_count
.type   itty_bi_gfx_frame_count, @function
itty_bi_gfx_frame_count:
    bnez    a3, .Lgfc_call
    li      a7, BIOS_VIDEO_FRAME_COUNT
    ecall
    li      t0, GFX_MASK30
    and     a0, a0, t0
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    ret
.Lgfc_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_gfx_frame_count, . - itty_bi_gfx_frame_count

/* wait_vsync() -> int (30-bit masked) */
.section .text.itty_bi_gfx_wait_vsync, "ax", @progbits
.global itty_bi_gfx_wait_vsync
.type   itty_bi_gfx_wait_vsync, @function
itty_bi_gfx_wait_vsync:
    bnez    a3, .Lgwv_call
    li      a7, BIOS_VIDEO_WAIT_VSYNC
    ecall
    li      t0, GFX_MASK30
    and     a0, a0, t0
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    ret
.Lgwv_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_gfx_wait_vsync, . - itty_bi_gfx_wait_vsync

/* get_ctrl() -> int */
.section .text.itty_bi_gfx_get_ctrl, "ax", @progbits
.global itty_bi_gfx_get_ctrl
.type   itty_bi_gfx_get_ctrl, @function
itty_bi_gfx_get_ctrl:
    bnez    a3, .Lggc_call
    li      t0, VIDEO_CTRL_BASE
    lw      a0, VIDEO_CTRL_FLAGS_OFF(t0)
    andi    a0, a0, GFX_CTRL_VALID_MASK
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    ret
.Lggc_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_gfx_get_ctrl, . - itty_bi_gfx_get_ctrl

/* set_ctrl(flags) -> null */
.section .text.itty_bi_gfx_set_ctrl, "ax", @progbits
.global itty_bi_gfx_set_ctrl
.type   itty_bi_gfx_set_ctrl, @function
itty_bi_gfx_set_ctrl:
    li      t0, 1
    bne     a3, t0, .Lgsc_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Lgsc_type
    srai    t1, t1, 1
    andi    t2, t1, ~GFX_CTRL_VALID_MASK
    bnez    t2, .Lgsc_dom
    li      t0, VIDEO_CTRL_BASE
    sw      t1, VIDEO_CTRL_FLAGS_OFF(t0)
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lgsc_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lgsc_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Lgsc_dom:  li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_gfx_set_ctrl, . - itty_bi_gfx_set_ctrl


/* ============================================================================
 * Layer 1: FRAMEBUF
 * ============================================================================ */

/* fb_clear(byte) -> null (32-bit word fill over 9,600 words) */
.section .text.itty_bi_gfx_fb_clear, "ax", @progbits
.global itty_bi_gfx_fb_clear
.type   itty_bi_gfx_fb_clear, @function
itty_bi_gfx_fb_clear:
    li      t0, 1
    bne     a3, t0, .Lgfb_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Lgfb_type
    srai    t1, t1, 1
    andi    t1, t1, 0xFF
    li      t2, 0x01010101
    mul     t1, t1, t2              /* replicate byte to 4 bytes */
    li      t0, VIDEO_FRAMEBUF_BASE
    li      t3, (VIDEO_FRAMEBUF_BASE + VIDEO_FRAMEBUF_SIZE)
.Lgfb_loop:
    sw      t1, 0(t0)
    addi    t0, t0, 4
    bltu    t0, t3, .Lgfb_loop
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lgfb_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lgfb_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.size itty_bi_gfx_fb_clear, . - itty_bi_gfx_fb_clear

.section .text.itty_bi_gfx_fb_write_range, "ax", @progbits
.global itty_bi_gfx_fb_write_range
.type   itty_bi_gfx_fb_write_range, @function
itty_bi_gfx_fb_write_range:
    li      a4, VIDEO_FRAMEBUF_BASE
    li      a5, VIDEO_FRAMEBUF_SIZE
    li      a6, 0
    li      a7, 0
    tail    _gfx_vram_range
.size itty_bi_gfx_fb_write_range, . - itty_bi_gfx_fb_write_range

.section .text.itty_bi_gfx_fb_read_range, "ax", @progbits
.global itty_bi_gfx_fb_read_range
.type   itty_bi_gfx_fb_read_range, @function
itty_bi_gfx_fb_read_range:
    li      a4, VIDEO_FRAMEBUF_BASE
    li      a5, VIDEO_FRAMEBUF_SIZE
    li      a6, 0
    li      a7, GFX_FLAG_READ
    tail    _gfx_vram_range
.size itty_bi_gfx_fb_read_range, . - itty_bi_gfx_fb_read_range

.section .text.itty_bi_gfx_fb_write_rect, "ax", @progbits
.global itty_bi_gfx_fb_write_rect
.type   itty_bi_gfx_fb_write_rect, @function
itty_bi_gfx_fb_write_rect:
    li      a4, VIDEO_FRAMEBUF_BASE
    li      a5, VIDEO_STRIDE_BYTES
    li      a6, VIDEO_HEIGHT
    li      a7, 0
    tail    _gfx_vram_rect
.size itty_bi_gfx_fb_write_rect, . - itty_bi_gfx_fb_write_rect

.section .text.itty_bi_gfx_fb_read_rect, "ax", @progbits
.global itty_bi_gfx_fb_read_rect
.type   itty_bi_gfx_fb_read_rect, @function
itty_bi_gfx_fb_read_rect:
    li      a4, VIDEO_FRAMEBUF_BASE
    li      a5, VIDEO_STRIDE_BYTES
    li      a6, VIDEO_HEIGHT
    li      a7, GFX_FLAG_READ
    tail    _gfx_vram_rect
.size itty_bi_gfx_fb_read_rect, . - itty_bi_gfx_fb_read_rect


/* ============================================================================
 * Layer 3: TEXT_BUF, TEXT_ATTR, FONT_RAM & BIOS_BLK_TEXT
 * ============================================================================ */

.section .text.itty_bi_gfx_text_write_range, "ax", @progbits
.global itty_bi_gfx_text_write_range
.type   itty_bi_gfx_text_write_range, @function
itty_bi_gfx_text_write_range:
    li      a4, VIDEO_TEXT_BUF_BASE
    li      a5, VIDEO_TEXT_BUF_SIZE
    li      a6, 0
    li      a7, 0
    tail    _gfx_vram_range
.size itty_bi_gfx_text_write_range, . - itty_bi_gfx_text_write_range

.section .text.itty_bi_gfx_text_read_range, "ax", @progbits
.global itty_bi_gfx_text_read_range
.type   itty_bi_gfx_text_read_range, @function
itty_bi_gfx_text_read_range:
    li      a4, VIDEO_TEXT_BUF_BASE
    li      a5, VIDEO_TEXT_BUF_SIZE
    li      a6, 0
    li      a7, GFX_FLAG_READ
    tail    _gfx_vram_range
.size itty_bi_gfx_text_read_range, . - itty_bi_gfx_text_read_range

.section .text.itty_bi_gfx_text_write_rect, "ax", @progbits
.global itty_bi_gfx_text_write_rect
.type   itty_bi_gfx_text_write_rect, @function
itty_bi_gfx_text_write_rect:
    li      a4, VIDEO_TEXT_BUF_BASE
    li      a5, VIDEO_TEXT_COLS
    li      a6, VIDEO_TEXT_ROWS
    li      a7, 0
    tail    _gfx_vram_rect
.size itty_bi_gfx_text_write_rect, . - itty_bi_gfx_text_write_rect

.section .text.itty_bi_gfx_text_read_rect, "ax", @progbits
.global itty_bi_gfx_text_read_rect
.type   itty_bi_gfx_text_read_rect, @function
itty_bi_gfx_text_read_rect:
    li      a4, VIDEO_TEXT_BUF_BASE
    li      a5, VIDEO_TEXT_COLS
    li      a6, VIDEO_TEXT_ROWS
    li      a7, GFX_FLAG_READ
    tail    _gfx_vram_rect
.size itty_bi_gfx_text_read_rect, . - itty_bi_gfx_text_read_rect

.section .text.itty_bi_gfx_attr_write_range, "ax", @progbits
.global itty_bi_gfx_attr_write_range
.type   itty_bi_gfx_attr_write_range, @function
itty_bi_gfx_attr_write_range:
    li      a4, VIDEO_TEXT_ATTR_BASE
    li      a5, VIDEO_TEXT_ATTR_SIZE
    li      a6, 0
    li      a7, GFX_FLAG_CHECK_ATTR
    tail    _gfx_vram_range
.size itty_bi_gfx_attr_write_range, . - itty_bi_gfx_attr_write_range

.section .text.itty_bi_gfx_attr_read_range, "ax", @progbits
.global itty_bi_gfx_attr_read_range
.type   itty_bi_gfx_attr_read_range, @function
itty_bi_gfx_attr_read_range:
    li      a4, VIDEO_TEXT_ATTR_BASE
    li      a5, VIDEO_TEXT_ATTR_SIZE
    li      a6, 0
    li      a7, GFX_FLAG_READ
    tail    _gfx_vram_range
.size itty_bi_gfx_attr_read_range, . - itty_bi_gfx_attr_read_range

.section .text.itty_bi_gfx_attr_write_rect, "ax", @progbits
.global itty_bi_gfx_attr_write_rect
.type   itty_bi_gfx_attr_write_rect, @function
itty_bi_gfx_attr_write_rect:
    li      a4, VIDEO_TEXT_ATTR_BASE
    li      a5, VIDEO_TEXT_COLS
    li      a6, VIDEO_TEXT_ROWS
    li      a7, GFX_FLAG_CHECK_ATTR
    tail    _gfx_vram_rect
.size itty_bi_gfx_attr_write_rect, . - itty_bi_gfx_attr_write_rect

.section .text.itty_bi_gfx_attr_read_rect, "ax", @progbits
.global itty_bi_gfx_attr_read_rect
.type   itty_bi_gfx_attr_read_rect, @function
itty_bi_gfx_attr_read_rect:
    li      a4, VIDEO_TEXT_ATTR_BASE
    li      a5, VIDEO_TEXT_COLS
    li      a6, VIDEO_TEXT_ROWS
    li      a7, GFX_FLAG_READ
    tail    _gfx_vram_rect
.size itty_bi_gfx_attr_read_rect, . - itty_bi_gfx_attr_read_rect

.section .text.itty_bi_gfx_font_write, "ax", @progbits
.global itty_bi_gfx_font_write
.type   itty_bi_gfx_font_write, @function
itty_bi_gfx_font_write:
    li      a4, VIDEO_FONT_RAM_BASE
    li      a5, VIDEO_FONT_GLYPHS
    li      a6, 3                   /* * 8 bytes/glyph */
    li      a7, 0
    tail    _gfx_vram_range
.size itty_bi_gfx_font_write, . - itty_bi_gfx_font_write

.section .text.itty_bi_gfx_font_read, "ax", @progbits
.global itty_bi_gfx_font_read
.type   itty_bi_gfx_font_read, @function
itty_bi_gfx_font_read:
    li      a4, VIDEO_FONT_RAM_BASE
    li      a5, VIDEO_FONT_GLYPHS
    li      a6, 3                   /* * 8 bytes/glyph */
    li      a7, GFX_FLAG_READ
    tail    _gfx_vram_range
.size itty_bi_gfx_font_read, . - itty_bi_gfx_font_read

.section .text.itty_bi_gfx_font_reset, "ax", @progbits
.global itty_bi_gfx_font_reset
.type   itty_bi_gfx_font_reset, @function
itty_bi_gfx_font_reset:
    bnez    a3, .Lgfr_call
    li      a7, BIOS_VIDEO_RESET_FONT
    ecall
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lgfr_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_gfx_font_reset, . - itty_bi_gfx_font_reset

.section .text.itty_bi_gfx_text_clear, "ax", @progbits
.global itty_bi_gfx_text_clear
.type   itty_bi_gfx_text_clear, @function
itty_bi_gfx_text_clear:
    bnez    a3, .Lgtc_call
    li      a7, BIOS_TEXT_CLEAR
    ecall
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lgtc_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_gfx_text_clear, . - itty_bi_gfx_text_clear

.section .text.itty_bi_gfx_text_putc, "ax", @progbits
.global itty_bi_gfx_text_putc
.type   itty_bi_gfx_text_putc, @function
itty_bi_gfx_text_putc:
    li      t0, 1
    bne     a3, t0, .Lgtpc_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Lgtpc_type
    srai    a0, t1, 1
    andi    a0, a0, 0xFF
    li      a7, BIOS_TEXT_PUTC
    ecall
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lgtpc_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lgtpc_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.size itty_bi_gfx_text_putc, . - itty_bi_gfx_text_putc

.section .text.itty_bi_gfx_text_puts, "ax", @progbits
.global itty_bi_gfx_text_puts
.type   itty_bi_gfx_text_puts, @function
itty_bi_gfx_text_puts:
    li      t0, 1
    bne     a3, t0, .Lgtps_call
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    lw      s0, 0(a2)
    mv      a0, s0
    call    _gfx_is_str
    beqz    a0, .Lgtps_type

    lw      t0, ITTY_STR_OFF_LEN(s0)
    srli    t0, t0, 1
    beqz    t0, .Lgtps_ok
    lw      s0, ITTY_STR_OFF_BUF(s0)
    addi    s0, s0, ITTY_RAWBUF_OFF_DATA
    add     s1, s0, t0
.Lgtps_loop:
    lbu     a0, 0(s0)
    li      a7, BIOS_TEXT_PUTC
    ecall
    addi    s0, s0, 1
    bltu    s0, s1, .Lgtps_loop
.Lgtps_ok:
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    j       .Lgtps_ret
.Lgtps_type:
    li      a0, 0; li a1, ITTY_ERR_TYPE
.Lgtps_ret:
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.Lgtps_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_gfx_text_puts, . - itty_bi_gfx_text_puts

.section .text.itty_bi_gfx_text_set_cursor, "ax", @progbits
.global itty_bi_gfx_text_set_cursor
.type   itty_bi_gfx_text_set_cursor, @function
itty_bi_gfx_text_set_cursor:
    li      t0, 2
    bne     a3, t0, .Lgtsc_call
    lw      t1, 0(a2)
    lw      t2, 4(a2)
    or      t3, t1, t2
    andi    t3, t3, 1
    bnez    t3, .Lgtsc_type
    srai    a0, t1, 1
    srai    a1, t2, 1
    li      a7, BIOS_TEXT_SET_CURSOR_POS
    ecall
    bltz    a0, .Lgtsc_dom
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lgtsc_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lgtsc_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Lgtsc_dom:  li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_gfx_text_set_cursor, . - itty_bi_gfx_text_set_cursor

.section .text.itty_bi_gfx_text_cursor_col, "ax", @progbits
.global itty_bi_gfx_text_cursor_col
.type   itty_bi_gfx_text_cursor_col, @function
itty_bi_gfx_text_cursor_col:
    bnez    a3, .Lgtcc_call
    li      a7, BIOS_TEXT_GET_CURSOR_POS
    ecall
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    ret
.Lgtcc_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_gfx_text_cursor_col, . - itty_bi_gfx_text_cursor_col

.section .text.itty_bi_gfx_text_cursor_row, "ax", @progbits
.global itty_bi_gfx_text_cursor_row
.type   itty_bi_gfx_text_cursor_row, @function
itty_bi_gfx_text_cursor_row:
    bnez    a3, .Lgtcr_call
    li      a7, BIOS_TEXT_GET_CURSOR_POS
    ecall
    slli    a0, a1, 1
    li      a1, ITTY_ERR_OK
    ret
.Lgtcr_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_gfx_text_cursor_row, . - itty_bi_gfx_text_cursor_row

.section .text.itty_bi_gfx_text_set_cursor_state, "ax", @progbits
.global itty_bi_gfx_text_set_cursor_state
.type   itty_bi_gfx_text_set_cursor_state, @function
itty_bi_gfx_text_set_cursor_state:
    li      t0, 2
    bne     a3, t0, .Lgtcs_call
    lw      t1, 0(a2)               /* vis (bool) */
    lw      t2, 4(a2)               /* blink_frames (int) */
    andi    t3, t2, 1
    bnez    t3, .Lgtcs_type
    li      a0, 0
    li      t3, ITTY_VAL_FALSE
    beq     t1, t3, 1f
    li      t3, ITTY_VAL_TRUE
    bne     t1, t3, .Lgtcs_type
    li      a0, 1
1:
    srai    a1, t2, 1
    li      a7, BIOS_TEXT_SET_CURSOR_STATE
    ecall
    bltz    a0, .Lgtcs_dom
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lgtcs_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lgtcs_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Lgtcs_dom:  li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_gfx_text_set_cursor_state, . - itty_bi_gfx_text_set_cursor_state

.section .text.itty_bi_gfx_text_scroll_up, "ax", @progbits
.global itty_bi_gfx_text_scroll_up
.type   itty_bi_gfx_text_scroll_up, @function
itty_bi_gfx_text_scroll_up:
    li      t0, 1
    bne     a3, t0, .Lgtsu_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Lgtsu_type
    srai    a0, t1, 1
    bltz    a0, .Lgtsu_dom
    li      a7, BIOS_TEXT_SCROLL_UP
    ecall
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lgtsu_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lgtsu_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Lgtsu_dom:  li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_gfx_text_scroll_up, . - itty_bi_gfx_text_scroll_up

.section .text.itty_bi_gfx_text_scroll_down, "ax", @progbits
.global itty_bi_gfx_text_scroll_down
.type   itty_bi_gfx_text_scroll_down, @function
itty_bi_gfx_text_scroll_down:
    li      t0, 1
    bne     a3, t0, .Lgtsd_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Lgtsd_type
    srai    a0, t1, 1
    bltz    a0, .Lgtsd_dom
    li      a7, BIOS_TEXT_SCROLL_DOWN
    ecall
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lgtsd_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lgtsd_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Lgtsd_dom:  li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_gfx_text_scroll_down, . - itty_bi_gfx_text_scroll_down

.section .text.itty_bi_gfx_text_set_attr, "ax", @progbits
.global itty_bi_gfx_text_set_attr
.type   itty_bi_gfx_text_set_attr, @function
itty_bi_gfx_text_set_attr:
    li      t0, 1
    bne     a3, t0, .Lgtsa_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Lgtsa_type
    srai    a0, t1, 1
    li      a7, BIOS_TEXT_SET_ATTR
    ecall
    bltz    a0, .Lgtsa_dom
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lgtsa_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lgtsa_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Lgtsa_dom:  li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_gfx_text_set_attr, . - itty_bi_gfx_text_set_attr

.section .text.itty_bi_gfx_text_get_attr, "ax", @progbits
.global itty_bi_gfx_text_get_attr
.type   itty_bi_gfx_text_get_attr, @function
itty_bi_gfx_text_get_attr:
    bnez    a3, .Lgtga_call
    li      a7, BIOS_TEXT_GET_ATTR
    ecall
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    ret
.Lgtga_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_gfx_text_get_attr, . - itty_bi_gfx_text_get_attr


/* ============================================================================
 * Layers 2 & 4: Hardware Sprites
 * ============================================================================ */

/* sprite_set(slot, x, y, pat, flags) -> null */
.section .text.itty_bi_gfx_sprite_set, "ax", @progbits
.global itty_bi_gfx_sprite_set
.type   itty_bi_gfx_sprite_set, @function
itty_bi_gfx_sprite_set:
    li      t0, 5
    bne     a3, t0, .Lgss_call
    lw      t0,  0(a2)              /* slot */
    lw      t1,  4(a2)              /* x */
    lw      t2,  8(a2)              /* y */
    lw      t3, 12(a2)              /* pat */
    lw      t4, 16(a2)              /* flags */
    or      t5, t0, t1
    or      t5, t5, t2
    or      t5, t5, t3
    or      t5, t5, t4
    andi    t5, t5, 1
    bnez    t5, .Lgss_type

    srai    t0, t0, 1               /* slot */
    srai    t1, t1, 1               /* x */
    srai    t2, t2, 1               /* y */
    srai    t3, t3, 1               /* pat */
    srai    t4, t4, 1               /* flags */

    li      t5, SPRITE_OAM_COUNT
    bgeu    t0, t5, .Lgss_dom
    li      t5, SPRITE_PAT_COUNT
    bgeu    t3, t5, .Lgss_dom
    /* Validate x, y fit in signed int16_t (-32768..32767) */
    li      t5, -32768
    blt     t1, t5, .Lgss_dom
    blt     t2, t5, .Lgss_dom
    li      t5, 32767
    bgt     t1, t5, .Lgss_dom
    bgt     t2, t5, .Lgss_dom
    /* Validate flags: bits [31:6] == 0 and blend [5:4] != 3 */
    andi    t5, t4, ~GFX_SPRITE_VALID_MASK
    bnez    t5, .Lgss_dom
    andi    t5, t4, SPRITE_BLEND_MASK
    li      t6, SPRITE_BLEND_MASK
    beq     t5, t6, .Lgss_dom

    li      t5, VIDEO_SPRITE_OAM_BASE
    slli    t0, t0, 3
    add     t5, t5, t0              /* OAM slot ptr */

    /* Pack atomic word [y:16 | x:16] and write pat/flags/reserved */
    slli    t1, t1, 16
    srli    t1, t1, 16              /* x & 0xFFFF */
    slli    t2, t2, 16              /* y << 16 */
    or      t1, t1, t2
    sw      t1, SPRITE_OAM_OFF_X(t5)
    sb      t3, SPRITE_OAM_OFF_PAT(t5)
    sb      t4, SPRITE_OAM_OFF_FLAGS(t5)
    sh      zero, 6(t5)             /* reserved = 0 */

    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lgss_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lgss_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Lgss_dom:  li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_gfx_sprite_set, . - itty_bi_gfx_sprite_set

/* sprite_move(slot, x, y) -> null */
.section .text.itty_bi_gfx_sprite_move, "ax", @progbits
.global itty_bi_gfx_sprite_move
.type   itty_bi_gfx_sprite_move, @function
itty_bi_gfx_sprite_move:
    li      t0, 3
    bne     a3, t0, .Lgsm_call
    lw      t0, 0(a2)
    lw      t1, 4(a2)
    lw      t2, 8(a2)
    or      t3, t0, t1
    or      t3, t3, t2
    andi    t3, t3, 1
    bnez    t3, .Lgsm_type

    srai    t0, t0, 1
    srai    t1, t1, 1
    srai    t2, t2, 1

    li      t3, SPRITE_OAM_COUNT
    bgeu    t0, t3, .Lgsm_dom
    li      t3, -32768
    blt     t1, t3, .Lgsm_dom
    blt     t2, t3, .Lgsm_dom
    li      t3, 32767
    bgt     t1, t3, .Lgsm_dom
    bgt     t2, t3, .Lgsm_dom

    li      t3, VIDEO_SPRITE_OAM_BASE
    slli    t0, t0, 3
    add     t3, t3, t0
    slli    t1, t1, 16
    srli    t1, t1, 16
    slli    t2, t2, 16
    or      t1, t1, t2
    sw      t1, SPRITE_OAM_OFF_X(t3)

    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lgsm_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lgsm_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Lgsm_dom:  li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_gfx_sprite_move, . - itty_bi_gfx_sprite_move

/* sprite_disable(slot) -> null */
.section .text.itty_bi_gfx_sprite_disable, "ax", @progbits
.global itty_bi_gfx_sprite_disable
.type   itty_bi_gfx_sprite_disable, @function
itty_bi_gfx_sprite_disable:
    li      t0, 1
    bne     a3, t0, .Lgsd_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Lgsd_type
    srai    t1, t1, 1
    li      t2, SPRITE_OAM_COUNT
    bgeu    t1, t2, .Lgsd_dom
    li      t0, VIDEO_SPRITE_OAM_BASE
    slli    t1, t1, 3
    add     t0, t0, t1
    sb      zero, SPRITE_OAM_OFF_FLAGS(t0)
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lgsd_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lgsd_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Lgsd_dom:  li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_gfx_sprite_disable, . - itty_bi_gfx_sprite_disable

/* sprite_disable_all() -> null */
.section .text.itty_bi_gfx_sprite_disable_all, "ax", @progbits
.global itty_bi_gfx_sprite_disable_all
.type   itty_bi_gfx_sprite_disable_all, @function
itty_bi_gfx_sprite_disable_all:
    bnez    a3, .Lgsda_call
    li      t0, VIDEO_SPRITE_OAM_BASE
    li      t1, SPRITE_OAM_COUNT
.Lgsda_loop:
    sb      zero, SPRITE_OAM_OFF_FLAGS(t0)
    addi    t0, t0, SPRITE_OAM_STRIDE
    addi    t1, t1, -1
    bnez    t1, .Lgsda_loop
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lgsda_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_gfx_sprite_disable_all, . - itty_bi_gfx_sprite_disable_all

.section .text.itty_bi_gfx_sprite_pat_write, "ax", @progbits
.global itty_bi_gfx_sprite_pat_write
.type   itty_bi_gfx_sprite_pat_write, @function
itty_bi_gfx_sprite_pat_write:
    li      a4, VIDEO_SPRITE_PAT_BASE
    li      a5, SPRITE_PAT_COUNT
    li      a6, 6                   /* * 64 bytes/pattern */
    li      a7, 0
    tail    _gfx_vram_range
.size itty_bi_gfx_sprite_pat_write, . - itty_bi_gfx_sprite_pat_write

.section .text.itty_bi_gfx_sprite_pat_read, "ax", @progbits
.global itty_bi_gfx_sprite_pat_read
.type   itty_bi_gfx_sprite_pat_read, @function
itty_bi_gfx_sprite_pat_read:
    li      a4, VIDEO_SPRITE_PAT_BASE
    li      a5, SPRITE_PAT_COUNT
    li      a6, 6                   /* * 64 bytes/pattern */
    li      a7, GFX_FLAG_READ
    tail    _gfx_vram_range
.size itty_bi_gfx_sprite_pat_read, . - itty_bi_gfx_sprite_pat_read
