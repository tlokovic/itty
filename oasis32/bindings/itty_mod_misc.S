/*
 * ============================================================================
 * Itty Oasis32 Bindings — `audio`, `led`, `sys`, `serial` (`itty_mod_misc.S`)
 * ============================================================================
 * Compact hardware & VM bindings over BIOS_BLK_AUDIO, BIOS_BLK_LED,
 * BIOS_BLK_SYS, DOS_SYS_VERSION, itty_gc_collect, and BIOS_BLK_SERIAL.
 *
 * ZERO `.bss` and ZERO `.data`.
 * ============================================================================
 */

#include "dos_abi.h"
#include "itty_vm.h"

#define MISC_MASK30             0x3FFFFFFF

.macro VM_API_CALL off
    lw      t0, VM_OFF_API_TABLE(a0)
    lw      t0, \off(t0)
    jalr    ra, t0, 0
.endm

.section .imod_hdr, "a", @progbits
.balign 4
.global _imod_hdr
_imod_hdr:
    .word   IMOD_MAGIC
    .half   ITTY_MOD_MISC
    .half   19
    .word   _imod_total_size
    .word   0                       /* init_off */
    .word   0                       /* state_size */
    /* audio (0..1) */
    .word   itty_bi_audio_tone - _imod_base
    .word   itty_bi_audio_stop - _imod_base
    /* led (2..3) */
    .word   itty_bi_led_write - _imod_base
    .word   itty_bi_led_read - _imod_base
    /* sys (4..9) */
    .word   itty_bi_sys_bios_version - _imod_base
    .word   itty_bi_sys_dos_version - _imod_base
    .word   itty_bi_sys_restart - _imod_base
    .word   itty_bi_sys_gc - _imod_base
    .word   itty_bi_sys_heap_free - _imod_base
    .word   itty_bi_sys_heap_used - _imod_base
    /* serial (10..18) */
    .word   itty_bi_ser_read_byte - _imod_base
    .word   itty_bi_ser_try_read_byte - _imod_base
    .word   itty_bi_ser_write_byte - _imod_base
    .word   itty_bi_ser_try_write_byte - _imod_base
    .word   itty_bi_ser_try_read_into - _imod_base
    .word   itty_bi_ser_write - _imod_base
    .word   itty_bi_ser_try_write - _imod_base
    .word   itty_bi_ser_get_stats - _imod_base
    .word   itty_bi_ser_reset_stats - _imod_base

.section .rodata.itty_mod_misc, "a", @progbits
_sk_rx_bytes:       .ascii "rx_bytes"
_sk_tx_bytes:       .ascii "tx_bytes"
_sk_rx_overrun:     .ascii "rx_overrun"
_sk_rx_framing:     .ascii "rx_framing"
_sk_rx_break:       .ascii "rx_break"
_sk_boot_retries:   .ascii "boot_retries"

.balign 4
_ser_stat_keys:
    .word   _sk_rx_bytes - _imod_base,     8
    .word   _sk_tx_bytes - _imod_base,     8
    .word   _sk_rx_overrun - _imod_base,   10
    .word   _sk_rx_framing - _imod_base,   10
    .word   _sk_rx_break - _imod_base,     8
    .word   _sk_boot_retries - _imod_base, 12


/* ============================================================================
 * audio Module
 * ============================================================================ */

/* tone(freq_hz) -> null */
.section .text.itty_bi_audio_tone, "ax", @progbits
.global itty_bi_audio_tone
.type   itty_bi_audio_tone, @function
itty_bi_audio_tone:
    li      t0, 1
    bne     a3, t0, .Lat_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Lat_type
    srai    a0, t1, 1
    li      a7, BIOS_AUDIO_TONE
    ecall
    bltz    a0, .Lat_dom
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lat_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lat_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Lat_dom:  li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_audio_tone, . - itty_bi_audio_tone

/* stop() -> null */
.section .text.itty_bi_audio_stop, "ax", @progbits
.global itty_bi_audio_stop
.type   itty_bi_audio_stop, @function
itty_bi_audio_stop:
    bnez    a3, .Las_call
    li      a0, 0
    li      a7, BIOS_AUDIO_TONE
    ecall
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Las_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_audio_stop, . - itty_bi_audio_stop


/* ============================================================================
 * led Module
 * ============================================================================ */

/* write(idx, on) -> null */
.section .text.itty_bi_led_write, "ax", @progbits
.global itty_bi_led_write
.type   itty_bi_led_write, @function
itty_bi_led_write:
    li      t0, 2
    bne     a3, t0, .Llw_call
    lw      t1, 0(a2)               /* idx (int) */
    lw      t2, 4(a2)               /* on (bool) */
    andi    t3, t1, 1
    bnez    t3, .Llw_type
    li      a1, 0
    li      t3, ITTY_VAL_FALSE
    beq     t2, t3, 1f
    li      t3, ITTY_VAL_TRUE
    bne     t2, t3, .Llw_type
    li      a1, 1
1:
    srai    a0, t1, 1
    li      a7, BIOS_LED_WRITE
    ecall
    bltz    a0, .Llw_dom
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Llw_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Llw_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Llw_dom:  li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_led_write, . - itty_bi_led_write

/* read(idx) -> bool */
.section .text.itty_bi_led_read, "ax", @progbits
.global itty_bi_led_read
.type   itty_bi_led_read, @function
itty_bi_led_read:
    li      t0, 1
    bne     a3, t0, .Llr_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Llr_type
    srai    a0, t1, 1
    li      a7, BIOS_LED_READ
    ecall
    bltz    a0, .Llr_dom
    beqz    a0, .Llr_false
    li      a0, ITTY_VAL_TRUE
    li      a1, ITTY_ERR_OK
    ret
.Llr_false:
    li      a0, ITTY_VAL_FALSE
    li      a1, ITTY_ERR_OK
    ret
.Llr_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Llr_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Llr_dom:  li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_led_read, . - itty_bi_led_read


/* ============================================================================
 * sys Module
 * ============================================================================ */

/* bios_version() -> int */
.section .text.itty_bi_sys_bios_version, "ax", @progbits
.global itty_bi_sys_bios_version
.type   itty_bi_sys_bios_version, @function
itty_bi_sys_bios_version:
    bnez    a3, .Lsbv_call
    li      a7, BIOS_SYS_VERSION
    ecall
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    ret
.Lsbv_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_sys_bios_version, . - itty_bi_sys_bios_version

/* dos_version() -> int */
.section .text.itty_bi_sys_dos_version, "ax", @progbits
.global itty_bi_sys_dos_version
.type   itty_bi_sys_dos_version, @function
itty_bi_sys_dos_version:
    bnez    a3, .Lsdv_call
    li      a7, DOS_SYS_VERSION
    ecall
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    ret
.Lsdv_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_sys_dos_version, . - itty_bi_sys_dos_version

/* restart() -> does not return */
.section .text.itty_bi_sys_restart, "ax", @progbits
.global itty_bi_sys_restart
.type   itty_bi_sys_restart, @function
itty_bi_sys_restart:
    bnez    a3, .Lsr_call
    li      a7, BIOS_SYS_REBOOT
    ecall
.Lsr_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_sys_restart, . - itty_bi_sys_restart

/* gc() -> null */
.section .text.itty_bi_sys_gc, "ax", @progbits
.global itty_bi_sys_gc
.type   itty_bi_sys_gc, @function
itty_bi_sys_gc:
    bnez    a3, .Lsgc_call
    addi    sp, sp, -16
    sw      ra, 12(sp)
    VM_API_CALL VM_API_OFF_GC_COLLECT   /* a0 == vm == gc_ctx */
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Lsgc_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_sys_gc, . - itty_bi_sys_gc

/* heap_free() -> int */
.section .text.itty_bi_sys_heap_free, "ax", @progbits
.global itty_bi_sys_heap_free
.type   itty_bi_sys_heap_free, @function
itty_bi_sys_heap_free:
    bnez    a3, .Lshf_call
    lw      t0, ITTY_GC_OFF_FROM_LIMIT(a0)
    lw      t1, ITTY_GC_OFF_ALLOC_PTR(a0)
    sub     a0, t0, t1
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    ret
.Lshf_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_sys_heap_free, . - itty_bi_sys_heap_free

/* heap_used() -> int */
.section .text.itty_bi_sys_heap_used, "ax", @progbits
.global itty_bi_sys_heap_used
.type   itty_bi_sys_heap_used, @function
itty_bi_sys_heap_used:
    bnez    a3, .Lshu_call
    lw      t0, ITTY_GC_OFF_ALLOC_PTR(a0)
    lw      t1, ITTY_GC_OFF_FROM_BASE(a0)
    sub     a0, t0, t1
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    ret
.Lshu_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_sys_heap_used, . - itty_bi_sys_heap_used


/* ============================================================================
 * serial Module
 * ============================================================================ */

/* read_byte() -> int (0..255) */
.section .text.itty_bi_ser_read_byte, "ax", @progbits
.global itty_bi_ser_read_byte
.type   itty_bi_ser_read_byte, @function
itty_bi_ser_read_byte:
    bnez    a3, .Lsrb_call
    li      a7, BIOS_SERIAL_READ
    ecall
    andi    a0, a0, 0xFF
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    ret
.Lsrb_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_ser_read_byte, . - itty_bi_ser_read_byte

/* try_read_byte() -> int | null */
.section .text.itty_bi_ser_try_read_byte, "ax", @progbits
.global itty_bi_ser_try_read_byte
.type   itty_bi_ser_try_read_byte, @function
itty_bi_ser_try_read_byte:
    bnez    a3, .Lstrb_call
    li      a7, BIOS_SERIAL_TRY_READ
    ecall
    bltz    a0, .Lstrb_empty
    andi    a0, a0, 0xFF
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    ret
.Lstrb_empty:
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lstrb_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_ser_try_read_byte, . - itty_bi_ser_try_read_byte

/* write_byte(b) -> null */
.section .text.itty_bi_ser_write_byte, "ax", @progbits
.global itty_bi_ser_write_byte
.type   itty_bi_ser_write_byte, @function
itty_bi_ser_write_byte:
    li      t0, 1
    bne     a3, t0, .Lswb_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Lswb_type
    srai    a0, t1, 1
    andi    a0, a0, 0xFF
    li      a7, BIOS_SERIAL_WRITE
    ecall
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lswb_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lswb_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.size itty_bi_ser_write_byte, . - itty_bi_ser_write_byte

/* try_write_byte(b) -> bool */
.section .text.itty_bi_ser_try_write_byte, "ax", @progbits
.global itty_bi_ser_try_write_byte
.type   itty_bi_ser_try_write_byte, @function
itty_bi_ser_try_write_byte:
    li      t0, 1
    bne     a3, t0, .Lstwb_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Lstwb_type
    srai    a0, t1, 1
    andi    a0, a0, 0xFF
    li      a7, BIOS_SERIAL_TRY_WRITE
    ecall
    bltz    a0, .Lstwb_false
    li      a0, ITTY_VAL_TRUE
    li      a1, ITTY_ERR_OK
    ret
.Lstwb_false:
    li      a0, ITTY_VAL_FALSE
    li      a1, ITTY_ERR_OK
    ret
.Lstwb_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lstwb_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.size itty_bi_ser_try_write_byte, . - itty_bi_ser_try_write_byte

/* try_read_into(buf, max_len) -> int */
.section .text.itty_bi_ser_try_read_into, "ax", @progbits
.global itty_bi_ser_try_read_into
.type   itty_bi_ser_try_read_into, @function
itty_bi_ser_try_read_into:
    li      t0, 2
    bne     a3, t0, .Lstri_call
    lw      t1, 0(a2)               /* buf Str */
    lw      t2, 4(a2)               /* max_len */
    andi    t3, t2, 1
    bnez    t3, .Lstri_type
    andi    t3, t1, ITTY_TAG_MASK
    li      t4, ITTY_TAG_OBJ
    bne     t3, t4, .Lstri_type
    lw      t3, ITTY_OBJ_OFF_HDR(t1)
    andi    t3, t3, ITTY_HDR_TYPE_MASK
    li      t4, ITTY_HDR_STR
    bne     t3, t4, .Lstri_type

    srai    t2, t2, 1               /* max_len */
    bltz    t2, .Lstri_dom
    beqz    t2, .Lstri_zero

    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)

    mv      s1, t2                  /* max_len */
    mv      a1, t1                  /* buf */
    mv      a2, s1
    VM_API_CALL VM_API_OFF_STR_RESERVE
    bnez    a1, .Lstri_err
    mv      s0, a0                  /* updated buf */

    lw      s2, ITTY_STR_OFF_BUF(s0)
    addi    s2, s2, ITTY_RAWBUF_OFF_DATA
    li      s3, 0                   /* n = 0 */
.Lstri_loop:
    bgeu    s3, s1, .Lstri_done
    li      a7, BIOS_SERIAL_TRY_READ
    ecall
    bltz    a0, .Lstri_done
    add     t0, s2, s3
    sb      a0, 0(t0)
    addi    s3, s3, 1
    j       .Lstri_loop
.Lstri_done:
    slli    t0, s3, 1
    sw      t0, ITTY_STR_OFF_LEN(s0)
    mv      a0, t0
    li      a1, ITTY_ERR_OK
    j       .Lstri_ret
.Lstri_err:
    li      a0, 0
.Lstri_ret:
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.Lstri_zero:
    sw      zero, ITTY_STR_OFF_LEN(t1)
    li      a0, 0
    li      a1, ITTY_ERR_OK
    ret
.Lstri_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lstri_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Lstri_dom:  li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_ser_try_read_into, . - itty_bi_ser_try_read_into

/* write(buf) -> null */
.section .text.itty_bi_ser_write, "ax", @progbits
.global itty_bi_ser_write
.type   itty_bi_ser_write, @function
itty_bi_ser_write:
    li      t0, 1
    bne     a3, t0, .Lsw_call
    lw      t1, 0(a2)
    andi    t2, t1, ITTY_TAG_MASK
    li      t3, ITTY_TAG_OBJ
    bne     t2, t3, .Lsw_type
    lw      t2, ITTY_OBJ_OFF_HDR(t1)
    andi    t2, t2, ITTY_HDR_TYPE_MASK
    li      t3, ITTY_HDR_STR
    bne     t2, t3, .Lsw_type

    lw      t2, ITTY_STR_OFF_LEN(t1)
    srli    t2, t2, 1
    beqz    t2, .Lsw_ok
    addi    sp, sp, -16
    sw      s0, 12(sp)
    sw      s1,  8(sp)
    lw      s0, ITTY_STR_OFF_BUF(t1)
    addi    s0, s0, ITTY_RAWBUF_OFF_DATA
    add     s1, s0, t2
.Lsw_loop:
    lbu     a0, 0(s0)
    li      a7, BIOS_SERIAL_WRITE
    ecall
    addi    s0, s0, 1
    bltu    s0, s1, .Lsw_loop
    lw      s1,  8(sp)
    lw      s0, 12(sp)
    addi    sp, sp, 16
.Lsw_ok:
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lsw_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lsw_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.size itty_bi_ser_write, . - itty_bi_ser_write

/* try_write(buf, off, len) -> int */
.section .text.itty_bi_ser_try_write, "ax", @progbits
.global itty_bi_ser_try_write
.type   itty_bi_ser_try_write, @function
itty_bi_ser_try_write:
    li      t0, 3
    bne     a3, t0, .Lstw_call
    lw      t1, 0(a2)               /* buf */
    lw      t2, 4(a2)               /* off */
    lw      t3, 8(a2)               /* len */
    or      t4, t2, t3
    andi    t4, t4, 1
    bnez    t4, .Lstw_type
    andi    t4, t1, ITTY_TAG_MASK
    li      t5, ITTY_TAG_OBJ
    bne     t4, t5, .Lstw_type
    lw      t4, ITTY_OBJ_OFF_HDR(t1)
    andi    t4, t4, ITTY_HDR_TYPE_MASK
    li      t5, ITTY_HDR_STR
    bne     t4, t5, .Lstw_type

    srai    t2, t2, 1               /* off */
    srai    t3, t3, 1               /* len */
    bltz    t2, .Lstw_dom
    bltz    t3, .Lstw_dom
    lw      t4, ITTY_STR_OFF_LEN(t1)
    srli    t4, t4, 1               /* slen */
    bgtu    t2, t4, .Lstw_dom
    sub     t5, t4, t2
    bgtu    t3, t5, .Lstw_dom
    beqz    t3, .Lstw_zero

    addi    sp, sp, -32
    sw      s0, 28(sp)
    sw      s1, 24(sp)
    sw      s2, 20(sp)
    lw      s0, ITTY_STR_OFF_BUF(t1)
    addi    s0, s0, ITTY_RAWBUF_OFF_DATA
    add     s0, s0, t2              /* ptr */
    mv      s1, t3                  /* len */
    li      s2, 0                   /* sent */
.Lstw_loop:
    bgeu    s2, s1, .Lstw_done
    add     t0, s0, s2
    lbu     a0, 0(t0)
    li      a7, BIOS_SERIAL_TRY_WRITE
    ecall
    bltz    a0, .Lstw_done
    addi    s2, s2, 1
    j       .Lstw_loop
.Lstw_done:
    slli    a0, s2, 1
    li      a1, ITTY_ERR_OK
    lw      s2, 20(sp)
    lw      s1, 24(sp)
    lw      s0, 28(sp)
    addi    sp, sp, 32
    ret
.Lstw_zero:
    li      a0, 0; li a1, ITTY_ERR_OK; ret
.Lstw_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lstw_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Lstw_dom:  li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_ser_try_write, . - itty_bi_ser_try_write

/* get_stats(out_map) -> null */
.section .text.itty_bi_ser_get_stats, "ax", @progbits
.global itty_bi_ser_get_stats
.type   itty_bi_ser_get_stats, @function
itty_bi_ser_get_stats:
    li      t0, 1
    bne     a3, t0, .Lsgs_call
    lw      t1, 0(a2)
    andi    t2, t1, ITTY_TAG_MASK
    li      t3, ITTY_TAG_OBJ
    bne     t2, t3, .Lsgs_type
    lw      t2, ITTY_OBJ_OFF_HDR(t1)
    andi    t2, t2, ITTY_HDR_TYPE_MASK
    li      t3, ITTY_HDR_MAP
    bne     t2, t3, .Lsgs_type

    addi    sp, sp, -64             /* 0..23: stats[6], 32..63: regs */
    sw      ra, 60(sp)
    sw      s0, 56(sp)
    sw      s1, 52(sp)
    sw      s2, 48(sp)
    sw      s3, 44(sp)

    mv      s0, a0                  /* vm */
    mv      s1, t1                  /* map */

    mv      a0, sp
    li      a7, BIOS_SERIAL_GET_STATS
    ecall

    li      s2, 0                   /* i = 0..5 */
    la      s3, _ser_stat_keys
.Lsgs_loop:
    li      t0, 6
    bgeu    s2, t0, .Lsgs_done
    slli    t1, s2, 2
    add     t1, sp, t1
    lw      a4, 0(t1)
    li      t2, MISC_MASK30
    and     a4, a4, t2
    slli    a4, a4, 1               /* 30-bit fixnum */
    mv      a0, s0
    mv      a1, s1
    lw      a2, 0(s3)               /* key offset from _imod_base */
    la      t0, _imod_base
    add     a2, a2, t0              /* key ptr */
    lw      a3, 4(s3)               /* key len */
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lsgs_err
    mv      s1, a0                  /* updated map */
    addi    s3, s3, 8
    addi    s2, s2, 1
    j       .Lsgs_loop
.Lsgs_done:
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    j       .Lsgs_ret
.Lsgs_err:
    li      a0, 0
.Lsgs_ret:
    lw      s3, 44(sp)
    lw      s2, 48(sp)
    lw      s1, 52(sp)
    lw      s0, 56(sp)
    lw      ra, 60(sp)
    addi    sp, sp, 64
    ret
.Lsgs_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lsgs_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.size itty_bi_ser_get_stats, . - itty_bi_ser_get_stats

/* reset_stats() -> null */
.section .text.itty_bi_ser_reset_stats, "ax", @progbits
.global itty_bi_ser_reset_stats
.type   itty_bi_ser_reset_stats, @function
itty_bi_ser_reset_stats:
    bnez    a3, .Lsrs_call
    li      a7, BIOS_SERIAL_RESET_STATS
    ecall
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Lsrs_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_ser_reset_stats, . - itty_bi_ser_reset_stats
