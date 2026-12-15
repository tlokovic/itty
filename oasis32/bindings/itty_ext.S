/*
 * ============================================================================
 * Itty Oasis32 Bindings — Extension Builtin Dispatcher (`itty_ext.S`)
 * ============================================================================
 * Dispatches `bi_id >= ITTY_BI_EXT_BASE` via `host_ops->call_ext`.
 * Keeps `itty_core` 100% free of BIOS/DOS/OAFS/VRAM dependencies.
 *
 * ZERO `.bss` so `itty_vm_stub` remains `.bss`-free for appended `"ITBC"`.
 * ============================================================================
 */

#include "itty_vm.h"

/* ----------------------------------------------------------------------------
 * itty_oasis32_ext_init()
 *   Initializes per-run binding state (anchors monotonic clock start_us).
 * ---------------------------------------------------------------------------- */
.section .text.itty_oasis32_ext_init, "ax", @progbits
.global itty_oasis32_ext_init
.type   itty_oasis32_ext_init, @function
itty_oasis32_ext_init:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    call    itty_mod_time_init
    call    itty_mod_file_init
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size itty_oasis32_ext_init, . - itty_oasis32_ext_init


/* ----------------------------------------------------------------------------
 * itty_oasis32_call_ext(a0 = vm, a1 = bi_id, a2 = args_ptr, a3 = argc)
 *   -> (a0 = result_val, a1 = err)
 * ---------------------------------------------------------------------------- */
.section .text.itty_oasis32_call_ext, "ax", @progbits
.global itty_oasis32_call_ext
.type   itty_oasis32_call_ext, @function
itty_oasis32_call_ext:
    addi    t0, a1, -ITTY_BI_EXT_BASE
    li      t1, (ITTY_BI_EXT_END - ITTY_BI_EXT_BASE)
    bgeu    t0, t1, .Lext_bad
    la      t2, _ext_jtab
    slli    t0, t0, 2
    add     t2, t2, t0
    lw      t2, 0(t2)
    jr      t2
.Lext_bad:
    li      a0, 0
    li      a1, ITTY_ERR_CALL
    ret
.size itty_oasis32_call_ext, . - itty_oasis32_call_ext

.section .rodata.itty_ext, "a", @progbits
.balign 4
_ext_jtab:
    /* time (60..64) */
    .word   itty_bi_time_ms
    .word   itty_bi_time_us
    .word   itty_bi_time_elapsed
    .word   itty_bi_time_sleep_ms
    .word   itty_bi_time_sleep_us
    /* file (65..84) */
    .word   itty_bi_file_err_str
    .word   itty_bi_file_open
    .word   itty_bi_file_create
    .word   itty_bi_file_close
    .word   itty_bi_file_read_into
    .word   itty_bi_file_write
    .word   itty_bi_file_seek
    .word   itty_bi_file_tell
    .word   itty_bi_file_truncate
    .word   itty_bi_file_read_all
    .word   itty_bi_file_read_all_into
    .word   itty_bi_file_write_all
    .word   itty_bi_file_append_all
    .word   itty_bi_file_stat
    .word   itty_bi_file_listdir
    .word   itty_bi_file_mkdir
    .word   itty_bi_file_remove
    .word   itty_bi_file_move
    .word   itty_bi_file_getcwd
    .word   itty_bi_file_chdir
    /* oasis32-dos (85..92) */
    .word   itty_bi_dos_yield
    .word   itty_bi_dos_set_gui_enabled
    .word   itty_bi_dos_is_gui_enabled
    .word   itty_bi_dos_console_clear
    .word   itty_bi_dos_set_busy_prompt
    .word   itty_bi_dos_response_set_enabled
    .word   itty_bi_dos_response_read
    .word   itty_bi_dos_response_try_read
    /* gfx (93..129) */
    .word   itty_bi_gfx_frame_count
    .word   itty_bi_gfx_wait_vsync
    .word   itty_bi_gfx_get_ctrl
    .word   itty_bi_gfx_set_ctrl
    .word   itty_bi_gfx_fb_clear
    .word   itty_bi_gfx_fb_write_range
    .word   itty_bi_gfx_fb_read_range
    .word   itty_bi_gfx_fb_write_rect
    .word   itty_bi_gfx_fb_read_rect
    .word   itty_bi_gfx_text_write_range
    .word   itty_bi_gfx_text_read_range
    .word   itty_bi_gfx_text_write_rect
    .word   itty_bi_gfx_text_read_rect
    .word   itty_bi_gfx_attr_write_range
    .word   itty_bi_gfx_attr_read_range
    .word   itty_bi_gfx_attr_write_rect
    .word   itty_bi_gfx_attr_read_rect
    .word   itty_bi_gfx_font_write
    .word   itty_bi_gfx_font_read
    .word   itty_bi_gfx_font_reset
    .word   itty_bi_gfx_text_clear
    .word   itty_bi_gfx_text_putc
    .word   itty_bi_gfx_text_puts
    .word   itty_bi_gfx_text_set_cursor
    .word   itty_bi_gfx_text_cursor_col
    .word   itty_bi_gfx_text_cursor_row
    .word   itty_bi_gfx_text_set_cursor_state
    .word   itty_bi_gfx_text_scroll_up
    .word   itty_bi_gfx_text_scroll_down
    .word   itty_bi_gfx_text_set_attr
    .word   itty_bi_gfx_text_get_attr
    .word   itty_bi_gfx_sprite_set
    .word   itty_bi_gfx_sprite_move
    .word   itty_bi_gfx_sprite_disable
    .word   itty_bi_gfx_sprite_disable_all
    .word   itty_bi_gfx_sprite_pat_write
    .word   itty_bi_gfx_sprite_pat_read
    /* input (130..146) */
    .word   itty_bi_inp_key_read
    .word   itty_bi_inp_key_try_read
    .word   itty_bi_inp_key_flush
    .word   itty_bi_inp_key_state
    .word   itty_bi_inp_key_to_ascii
    .word   itty_bi_inp_key_set_repeat
    .word   itty_bi_inp_key_repeat_delay
    .word   itty_bi_inp_key_repeat_rate
    .word   itty_bi_inp_mouse_pos_read
    .word   itty_bi_inp_mouse_pos_try_read
    .word   itty_bi_inp_mouse_pos_drain
    .word   itty_bi_inp_mouse_pos_flush
    .word   itty_bi_inp_mouse_btn_read
    .word   itty_bi_inp_mouse_btn_try_read
    .word   itty_bi_inp_mouse_btn_flush
    .word   itty_bi_inp_mouse_state
    .word   itty_bi_inp_mouse_set_pos
    /* audio (147..148) */
    .word   itty_bi_audio_tone
    .word   itty_bi_audio_stop
    /* led (149..150) */
    .word   itty_bi_led_write
    .word   itty_bi_led_read
    /* sys (151..156) */
    .word   itty_bi_sys_bios_version
    .word   itty_bi_sys_dos_version
    .word   itty_bi_sys_restart
    .word   itty_bi_sys_gc
    .word   itty_bi_sys_heap_free
    .word   itty_bi_sys_heap_used
    /* serial (157..165) */
    .word   itty_bi_ser_read_byte
    .word   itty_bi_ser_try_read_byte
    .word   itty_bi_ser_write_byte
    .word   itty_bi_ser_try_write_byte
    .word   itty_bi_ser_try_read_into
    .word   itty_bi_ser_write
    .word   itty_bi_ser_try_write
    .word   itty_bi_ser_get_stats
    .word   itty_bi_ser_reset_stats
