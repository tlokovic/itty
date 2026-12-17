/*
 * ============================================================================
 * Itty Oasis32 Bindings — `input` Module (`itty_mod_input.S`)
 * ============================================================================
 * Zero-allocation keyboard and mouse bindings over `BIOS_BLK_INPUT`
 * (`help bios-input`, `include/abi/devices.h`).
 *
 * ZERO `.bss` and ZERO `.data`.
 * ============================================================================
 */

#include "abi/devices.h"
#include "abi/bios_abi.h"
#include "itty_vm.h"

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
    .half   ITTY_MOD_INPUT
    .half   17
    .word   _imod_total_size
    .word   0                       /* init_off */
    .word   0                       /* state_size */
    .word   itty_bi_inp_key_read - _imod_base
    .word   itty_bi_inp_key_try_read - _imod_base
    .word   itty_bi_inp_key_flush - _imod_base
    .word   itty_bi_inp_key_state - _imod_base
    .word   itty_bi_inp_key_to_ascii - _imod_base
    .word   itty_bi_inp_key_set_repeat - _imod_base
    .word   itty_bi_inp_key_repeat_delay - _imod_base
    .word   itty_bi_inp_key_repeat_rate - _imod_base
    .word   itty_bi_inp_mouse_pos_read - _imod_base
    .word   itty_bi_inp_mouse_pos_try_read - _imod_base
    .word   itty_bi_inp_mouse_pos_drain - _imod_base
    .word   itty_bi_inp_mouse_pos_flush - _imod_base
    .word   itty_bi_inp_mouse_btn_read - _imod_base
    .word   itty_bi_inp_mouse_btn_try_read - _imod_base
    .word   itty_bi_inp_mouse_btn_flush - _imod_base
    .word   itty_bi_inp_mouse_state - _imod_base
    .word   itty_bi_inp_mouse_set_pos - _imod_base

.section .rodata.itty_mod_input, "a", @progbits
_ik_code:       .ascii "code"
_ik_mods:       .ascii "mods"
_ik_down:       .ascii "down"
_ik_repeat:     .ascii "repeat"
_ik_x:          .ascii "x"
_ik_y:          .ascii "y"
_ik_dx:         .ascii "dx"
_ik_dy:         .ascii "dy"
_ik_dwheel:     .ascii "dwheel"
_ik_btn:        .ascii "btn"
_ik_state:      .ascii "state"
_ik_buttons:    .ascii "buttons"


/* ============================================================================
 * Internal Helpers
 * ============================================================================ */

/* _inp_is_map(a0 = val) -> a0 = 1 if Map else 0 */
.section .text._inp_is_map, "ax", @progbits
.type   _inp_is_map, @function
_inp_is_map:
    andi    t0, a0, ITTY_TAG_MASK
    li      t1, ITTY_TAG_OBJ
    bne     t0, t1, .Liim_no
    lw      t0, ITTY_OBJ_OFF_HDR(a0)
    andi    t0, t0, ITTY_HDR_TYPE_MASK
    li      t1, ITTY_HDR_MAP
    bne     t0, t1, .Liim_no
    li      a0, 1
    ret
.Liim_no:
    li      a0, 0
    ret
.size _inp_is_map, . - _inp_is_map

/* _inp_fill_key_map(a0 = vm, a1 = map, a2 = key_event) -> (a0 = map, a1 = err) */
.section .text._inp_fill_key_map, "ax", @progbits
.type   _inp_fill_key_map, @function
_inp_fill_key_map:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    mv      s0, a0                  /* vm */
    mv      s1, a2                  /* event */

    /* code */
    la      a2, _ik_code
    li      a3, 4
    andi    a4, s1, KEY_EVENT_CODE_MASK
    slli    a4, a4, 1
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lifkm_ret

    /* mods */
    mv      a1, a0
    mv      a0, s0
    la      a2, _ik_mods
    li      a3, 4
    srli    a4, s1, KEY_EVENT_MOD_SHIFT
    andi    a4, a4, 0xFF
    slli    a4, a4, 1
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lifkm_ret

    /* down */
    mv      a1, a0
    mv      a0, s0
    la      a2, _ik_down
    li      a3, 4
    li      t0, KEY_EVENT_DOWN_BIT
    and     t0, s1, t0
    li      a4, ITTY_VAL_FALSE
    beqz    t0, 1f
    li      a4, ITTY_VAL_TRUE
1:
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lifkm_ret

    /* repeat */
    mv      a1, a0
    mv      a0, s0
    la      a2, _ik_repeat
    li      a3, 6
    li      t0, KEY_EVENT_REPEAT_BIT
    and     t0, s1, t0
    li      a4, ITTY_VAL_FALSE
    beqz    t0, 2f
    li      a4, ITTY_VAL_TRUE
2:
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR

.Lifkm_ret:
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _inp_fill_key_map, . - _inp_fill_key_map


/* _inp_fill_mpos_map(a0 = vm, a1 = map, a2 = x, a3 = y, a4 = dx, a5 = dy, a6 = dwheel)
 *   -> (a0 = map, a1 = err) */
.section .text._inp_fill_mpos_map, "ax", @progbits
.type   _inp_fill_mpos_map, @function
_inp_fill_mpos_map:
    addi    sp, sp, -48
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)
    sw      s3, 28(sp)
    sw      s4, 24(sp)
    mv      s0, a0                  /* vm */
    mv      s1, a3                  /* y */
    mv      s2, a4                  /* dx */
    mv      s3, a5                  /* dy */
    mv      s4, a6                  /* dwheel */

    /* x */
    slli    a4, a2, 1
    la      a2, _ik_x
    li      a3, 1
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lifmp_ret

    /* y */
    mv      a1, a0
    mv      a0, s0
    la      a2, _ik_y
    li      a3, 1
    slli    a4, s1, 1
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lifmp_ret

    /* dx */
    mv      a1, a0
    mv      a0, s0
    la      a2, _ik_dx
    li      a3, 2
    slli    a4, s2, 1
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lifmp_ret

    /* dy */
    mv      a1, a0
    mv      a0, s0
    la      a2, _ik_dy
    li      a3, 2
    slli    a4, s3, 1
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lifmp_ret

    /* dwheel */
    mv      a1, a0
    mv      a0, s0
    la      a2, _ik_dwheel
    li      a3, 6
    slli    a4, s4, 1
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR

.Lifmp_ret:
    lw      s4, 24(sp)
    lw      s3, 28(sp)
    lw      s2, 32(sp)
    lw      s1, 36(sp)
    lw      s0, 40(sp)
    lw      ra, 44(sp)
    addi    sp, sp, 48
    ret
.size _inp_fill_mpos_map, . - _inp_fill_mpos_map


/* _inp_fill_mbtn_map(a0 = vm, a1 = map, a2 = btn_event, a3 = x, a4 = y)
 *   -> (a0 = map, a1 = err) */
.section .text._inp_fill_mbtn_map, "ax", @progbits
.type   _inp_fill_mbtn_map, @function
_inp_fill_mbtn_map:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    mv      s0, a0                  /* vm */
    mv      s1, a2                  /* btn_event */
    mv      s2, a3                  /* x */
    mv      s3, a4                  /* y */

    /* btn */
    la      a2, _ik_btn
    li      a3, 3
    andi    a4, s1, MOUSE_EVENT_BTN_MASK
    slli    a4, a4, 1
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lifmb_ret

    /* state */
    mv      a1, a0
    mv      a0, s0
    la      a2, _ik_state
    li      a3, 5
    srli    a4, s1, MOUSE_EVENT_STATE_SHIFT
    andi    a4, a4, 0xFF
    slli    a4, a4, 1
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lifmb_ret

    /* down */
    mv      a1, a0
    mv      a0, s0
    la      a2, _ik_down
    li      a3, 4
    li      t0, MOUSE_EVENT_DOWN_BIT
    and     t0, s1, t0
    li      a4, ITTY_VAL_FALSE
    beqz    t0, 1f
    li      a4, ITTY_VAL_TRUE
1:
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lifmb_ret

    /* x */
    mv      a1, a0
    mv      a0, s0
    la      a2, _ik_x
    li      a3, 1
    slli    a4, s2, 1
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lifmb_ret

    /* y */
    mv      a1, a0
    mv      a0, s0
    la      a2, _ik_y
    li      a3, 1
    slli    a4, s3, 1
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR

.Lifmb_ret:
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _inp_fill_mbtn_map, . - _inp_fill_mbtn_map


/* ============================================================================
 * Keyboard Builtins
 * ============================================================================ */

/* key_read(out_map) -> null */
.section .text.itty_bi_inp_key_read, "ax", @progbits
.global itty_bi_inp_key_read
.type   itty_bi_inp_key_read, @function
itty_bi_inp_key_read:
    li      t0, 1
    bne     a3, t0, .Likr_call
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    mv      s0, a0
    lw      s1, 0(a2)
    mv      a0, s1
    call    _inp_is_map
    beqz    a0, .Likr_type
    li      a7, BIOS_KEYBOARD_READ
    ecall
    mv      a2, a0
    mv      a0, s0
    mv      a1, s1
    call    _inp_fill_key_map
    bnez    a1, .Likr_err
    li      a0, ITTY_VAL_NULL
    j       .Likr_ret
.Likr_type:
    li      a1, ITTY_ERR_TYPE
.Likr_err:
    li      a0, 0
.Likr_ret:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Likr_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_inp_key_read, . - itty_bi_inp_key_read

/* key_try_read(out_map) -> bool */
.section .text.itty_bi_inp_key_try_read, "ax", @progbits
.global itty_bi_inp_key_try_read
.type   itty_bi_inp_key_try_read, @function
itty_bi_inp_key_try_read:
    li      t0, 1
    bne     a3, t0, .Liktr_call
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    mv      s0, a0
    lw      s1, 0(a2)
    mv      a0, s1
    call    _inp_is_map
    beqz    a0, .Liktr_type
    li      a7, BIOS_KEYBOARD_TRY_READ
    ecall
    bltz    a0, .Liktr_empty
    mv      a2, a0
    mv      a0, s0
    mv      a1, s1
    call    _inp_fill_key_map
    bnez    a1, .Liktr_err
    li      a0, ITTY_VAL_TRUE
    j       .Liktr_ret
.Liktr_empty:
    li      a0, ITTY_VAL_FALSE
    li      a1, ITTY_ERR_OK
    j       .Liktr_ret
.Liktr_type:
    li      a1, ITTY_ERR_TYPE
.Liktr_err:
    li      a0, 0
.Liktr_ret:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Liktr_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_inp_key_try_read, . - itty_bi_inp_key_try_read

/* key_flush() -> null */
.section .text.itty_bi_inp_key_flush, "ax", @progbits
.global itty_bi_inp_key_flush
.type   itty_bi_inp_key_flush, @function
itty_bi_inp_key_flush:
    bnez    a3, .Likf_call
    li      a7, BIOS_KEYBOARD_FLUSH
    ecall
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Likf_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_inp_key_flush, . - itty_bi_inp_key_flush

/* key_state(out_vec) -> mods */
.section .text.itty_bi_inp_key_state, "ax", @progbits
.global itty_bi_inp_key_state
.type   itty_bi_inp_key_state, @function
itty_bi_inp_key_state:
    li      t0, 1
    bne     a3, t0, .Liks_call
    lw      t1, 0(a2)               /* out_vec */
    andi    t2, t1, ITTY_TAG_MASK
    li      t3, ITTY_TAG_OBJ
    bne     t2, t3, .Liks_type
    lw      t2, ITTY_OBJ_OFF_HDR(t1)
    andi    t2, t2, ITTY_HDR_TYPE_MASK
    li      t3, ITTY_HDR_VEC
    bne     t2, t3, .Liks_type

    addi    sp, sp, -48             /* 0..7: key_buf, 16..47: regs */
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)
    sw      s3, 28(sp)
    sw      s4, 24(sp)

    mv      s0, a0                  /* vm */
    mv      s1, t1                  /* out_vec */

    lw      t0, VM_OFF_API_TABLE(s0)
    lw      t0, VM_API_OFF_VEC_CLEAR(t0)
    mv      a0, s1
    jalr    ra, t0, 0

    mv      a0, sp
    li      a7, BIOS_KEYBOARD_STATE
    ecall                           /* a0 = count (0..6), a1 = mods */
    mv      s2, a0                  /* count */
    mv      s3, a1                  /* mods */
    li      s4, 0                   /* i */
.Liks_loop:
    bgeu    s4, s2, .Liks_done
    add     t0, sp, s4
    lbu     a2, 0(t0)
    slli    a2, a2, 1               /* keycode fixnum */
    mv      a0, s0
    mv      a1, s1
    VM_API_CALL VM_API_OFF_VEC_PUSH
    bnez    a1, .Liks_err
    mv      s1, a0                  /* updated vec */
    addi    s4, s4, 1
    j       .Liks_loop
.Liks_done:
    slli    a0, s3, 1               /* mods fixnum */
    li      a1, ITTY_ERR_OK
    j       .Liks_ret
.Liks_err:
    li      a0, 0
.Liks_ret:
    lw      s4, 24(sp)
    lw      s3, 28(sp)
    lw      s2, 32(sp)
    lw      s1, 36(sp)
    lw      s0, 40(sp)
    lw      ra, 44(sp)
    addi    sp, sp, 48
    ret
.Liks_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Liks_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.size itty_bi_inp_key_state, . - itty_bi_inp_key_state

/* key_to_ascii(code, mods) -> int */
.section .text.itty_bi_inp_key_to_ascii, "ax", @progbits
.global itty_bi_inp_key_to_ascii
.type   itty_bi_inp_key_to_ascii, @function
itty_bi_inp_key_to_ascii:
    li      t0, 2
    bne     a3, t0, .Likta_call
    lw      t1, 0(a2)
    lw      t2, 4(a2)
    or      t3, t1, t2
    andi    t3, t3, 1
    bnez    t3, .Likta_type
    srai    a0, t1, 1
    srai    a1, t2, 1
    li      a7, BIOS_KEYBOARD_KEYCODE_TO_ASCII
    ecall
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    ret
.Likta_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Likta_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.size itty_bi_inp_key_to_ascii, . - itty_bi_inp_key_to_ascii

/* key_set_repeat(delay_ms, rate_ms) -> null */
.section .text.itty_bi_inp_key_set_repeat, "ax", @progbits
.global itty_bi_inp_key_set_repeat
.type   itty_bi_inp_key_set_repeat, @function
itty_bi_inp_key_set_repeat:
    li      t0, 2
    bne     a3, t0, .Liksr_call
    lw      t1, 0(a2)
    lw      t2, 4(a2)
    or      t3, t1, t2
    andi    t3, t3, 1
    bnez    t3, .Liksr_type
    srai    a0, t1, 1
    srai    a1, t2, 1
    li      a7, BIOS_KEYBOARD_SET_REPEAT
    ecall
    bltz    a0, .Liksr_dom
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Liksr_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Liksr_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Liksr_dom:  li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_inp_key_set_repeat, . - itty_bi_inp_key_set_repeat

/* key_repeat_delay() -> int */
.section .text.itty_bi_inp_key_repeat_delay, "ax", @progbits
.global itty_bi_inp_key_repeat_delay
.type   itty_bi_inp_key_repeat_delay, @function
itty_bi_inp_key_repeat_delay:
    bnez    a3, .Likrd_call
    li      a7, BIOS_KEYBOARD_GET_REPEAT
    ecall
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    ret
.Likrd_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_inp_key_repeat_delay, . - itty_bi_inp_key_repeat_delay

/* key_repeat_rate() -> int */
.section .text.itty_bi_inp_key_repeat_rate, "ax", @progbits
.global itty_bi_inp_key_repeat_rate
.type   itty_bi_inp_key_repeat_rate, @function
itty_bi_inp_key_repeat_rate:
    bnez    a3, .Likrr_call
    li      a7, BIOS_KEYBOARD_GET_REPEAT
    ecall
    slli    a0, a1, 1
    li      a1, ITTY_ERR_OK
    ret
.Likrr_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_inp_key_repeat_rate, . - itty_bi_inp_key_repeat_rate


/* ============================================================================
 * Mouse Builtins
 * ============================================================================ */

/* mouse_pos_read(out_map) -> null */
.section .text.itty_bi_inp_mouse_pos_read, "ax", @progbits
.global itty_bi_inp_mouse_pos_read
.type   itty_bi_inp_mouse_pos_read, @function
itty_bi_inp_mouse_pos_read:
    li      t0, 1
    bne     a3, t0, .Limpr_call
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    mv      s0, a0
    lw      s1, 0(a2)
    mv      a0, s1
    call    _inp_is_map
    beqz    a0, .Limpr_type
    li      a7, BIOS_MOUSE_POS_READ
    ecall                           /* a1=x, a2=y, a3=dx, a4=dy, a5=dwheel */
    mv      a6, a5
    mv      a5, a4
    mv      a4, a3
    mv      a3, a2
    mv      a2, a1
    mv      a1, s1
    mv      a0, s0
    call    _inp_fill_mpos_map
    bnez    a1, .Limpr_err
    li      a0, ITTY_VAL_NULL
    j       .Limpr_ret
.Limpr_type: li a1, ITTY_ERR_TYPE
.Limpr_err:  li a0, 0
.Limpr_ret:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Limpr_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_inp_mouse_pos_read, . - itty_bi_inp_mouse_pos_read

/* mouse_pos_try_read(out_map) -> bool */
.section .text.itty_bi_inp_mouse_pos_try_read, "ax", @progbits
.global itty_bi_inp_mouse_pos_try_read
.type   itty_bi_inp_mouse_pos_try_read, @function
itty_bi_inp_mouse_pos_try_read:
    li      t0, 1
    bne     a3, t0, .Limptr_call
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    mv      s0, a0
    lw      s1, 0(a2)
    mv      a0, s1
    call    _inp_is_map
    beqz    a0, .Limptr_type
    li      a7, BIOS_MOUSE_POS_TRY_READ
    ecall
    bltz    a0, .Limptr_empty
    mv      a6, a5
    mv      a5, a4
    mv      a4, a3
    mv      a3, a2
    mv      a2, a1
    mv      a1, s1
    mv      a0, s0
    call    _inp_fill_mpos_map
    bnez    a1, .Limptr_err
    li      a0, ITTY_VAL_TRUE
    j       .Limptr_ret
.Limptr_empty:
    li      a0, ITTY_VAL_FALSE
    li      a1, ITTY_ERR_OK
    j       .Limptr_ret
.Limptr_type: li a1, ITTY_ERR_TYPE
.Limptr_err:  li a0, 0
.Limptr_ret:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Limptr_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_inp_mouse_pos_try_read, . - itty_bi_inp_mouse_pos_try_read

/* mouse_pos_drain(out_map) -> count */
.section .text.itty_bi_inp_mouse_pos_drain, "ax", @progbits
.global itty_bi_inp_mouse_pos_drain
.type   itty_bi_inp_mouse_pos_drain, @function
itty_bi_inp_mouse_pos_drain:
    li      t0, 1
    bne     a3, t0, .Limpd_call
    addi    sp, sp, -48
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)              /* count */
    sw      s3, 28(sp)              /* x */
    sw      s4, 24(sp)              /* y */
    sw      s5, 20(sp)              /* dx_sum */
    sw      s6, 16(sp)              /* dy_sum */
    sw      s7, 12(sp)              /* dwheel_sum */

    mv      s0, a0
    lw      s1, 0(a2)
    mv      a0, s1
    call    _inp_is_map
    beqz    a0, .Limpd_type

    li      s2, 0
    li      s5, 0
    li      s6, 0
    li      s7, 0
.Limpd_loop:
    li      a7, BIOS_MOUSE_POS_TRY_READ
    ecall
    bltz    a0, .Limpd_done
    addi    s2, s2, 1
    mv      s3, a1
    mv      s4, a2
    add     s5, s5, a3
    add     s6, s6, a4
    add     s7, s7, a5
    j       .Limpd_loop

.Limpd_done:
    bnez    s2, .Limpd_fill
    li      a7, BIOS_MOUSE_STATE
    ecall                           /* a1 = x, a2 = y */
    mv      s3, a1
    mv      s4, a2

.Limpd_fill:
    mv      a0, s0
    mv      a1, s1
    mv      a2, s3
    mv      a3, s4
    mv      a4, s5
    mv      a5, s6
    mv      a6, s7
    call    _inp_fill_mpos_map
    bnez    a1, .Limpd_err
    slli    a0, s2, 1
    j       .Limpd_ret
.Limpd_type: li a1, ITTY_ERR_TYPE
.Limpd_err:  li a0, 0
.Limpd_ret:
    lw      s7, 12(sp)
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
.Limpd_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_inp_mouse_pos_drain, . - itty_bi_inp_mouse_pos_drain

/* mouse_pos_flush() -> null */
.section .text.itty_bi_inp_mouse_pos_flush, "ax", @progbits
.global itty_bi_inp_mouse_pos_flush
.type   itty_bi_inp_mouse_pos_flush, @function
itty_bi_inp_mouse_pos_flush:
    bnez    a3, .Limpf_call
    li      a7, BIOS_MOUSE_POS_FLUSH
    ecall
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Limpf_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_inp_mouse_pos_flush, . - itty_bi_inp_mouse_pos_flush

/* mouse_btn_read(out_map) -> null */
.section .text.itty_bi_inp_mouse_btn_read, "ax", @progbits
.global itty_bi_inp_mouse_btn_read
.type   itty_bi_inp_mouse_btn_read, @function
itty_bi_inp_mouse_btn_read:
    li      t0, 1
    bne     a3, t0, .Limbr_call
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    mv      s0, a0
    lw      s1, 0(a2)
    mv      a0, s1
    call    _inp_is_map
    beqz    a0, .Limbr_type
    li      a7, BIOS_MOUSE_BUTTON_READ
    ecall                           /* a0 = evt, a1 = x, a2 = y */
    mv      a4, a2
    mv      a3, a1
    mv      a2, a0
    mv      a1, s1
    mv      a0, s0
    call    _inp_fill_mbtn_map
    bnez    a1, .Limbr_err
    li      a0, ITTY_VAL_NULL
    j       .Limbr_ret
.Limbr_type: li a1, ITTY_ERR_TYPE
.Limbr_err:  li a0, 0
.Limbr_ret:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Limbr_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_inp_mouse_btn_read, . - itty_bi_inp_mouse_btn_read

/* mouse_btn_try_read(out_map) -> bool */
.section .text.itty_bi_inp_mouse_btn_try_read, "ax", @progbits
.global itty_bi_inp_mouse_btn_try_read
.type   itty_bi_inp_mouse_btn_try_read, @function
itty_bi_inp_mouse_btn_try_read:
    li      t0, 1
    bne     a3, t0, .Limbtr_call
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    sw      s1,  4(sp)
    mv      s0, a0
    lw      s1, 0(a2)
    mv      a0, s1
    call    _inp_is_map
    beqz    a0, .Limbtr_type
    li      a7, BIOS_MOUSE_BUTTON_TRY_READ
    ecall
    bltz    a0, .Limbtr_empty
    mv      a4, a2
    mv      a3, a1
    mv      a2, a0
    mv      a1, s1
    mv      a0, s0
    call    _inp_fill_mbtn_map
    bnez    a1, .Limbtr_err
    li      a0, ITTY_VAL_TRUE
    j       .Limbtr_ret
.Limbtr_empty:
    li      a0, ITTY_VAL_FALSE
    li      a1, ITTY_ERR_OK
    j       .Limbtr_ret
.Limbtr_type: li a1, ITTY_ERR_TYPE
.Limbtr_err:  li a0, 0
.Limbtr_ret:
    lw      s1,  4(sp)
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Limbtr_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_inp_mouse_btn_try_read, . - itty_bi_inp_mouse_btn_try_read

/* mouse_btn_flush() -> null */
.section .text.itty_bi_inp_mouse_btn_flush, "ax", @progbits
.global itty_bi_inp_mouse_btn_flush
.type   itty_bi_inp_mouse_btn_flush, @function
itty_bi_inp_mouse_btn_flush:
    bnez    a3, .Limbf_call
    li      a7, BIOS_MOUSE_BUTTON_FLUSH
    ecall
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Limbf_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_inp_mouse_btn_flush, . - itty_bi_inp_mouse_btn_flush

/* mouse_state(out_map) -> null */
.section .text.itty_bi_inp_mouse_state, "ax", @progbits
.global itty_bi_inp_mouse_state
.type   itty_bi_inp_mouse_state, @function
itty_bi_inp_mouse_state:
    li      t0, 1
    bne     a3, t0, .Lims_call
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    mv      s0, a0
    lw      s1, 0(a2)
    mv      a0, s1
    call    _inp_is_map
    beqz    a0, .Lims_type

    li      a7, BIOS_MOUSE_STATE
    ecall                           /* a0 = buttons, a1 = x, a2 = y */
    mv      s2, a1                  /* x */
    mv      s3, a2                  /* y */

    slli    a4, a0, 1
    mv      a0, s0
    mv      a1, s1
    la      a2, _ik_buttons
    li      a3, 7
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lims_err

    mv      a1, a0
    mv      a0, s0
    la      a2, _ik_x
    li      a3, 1
    slli    a4, s2, 1
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lims_err

    mv      a1, a0
    mv      a0, s0
    la      a2, _ik_y
    li      a3, 1
    slli    a4, s3, 1
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lims_err
    li      a0, ITTY_VAL_NULL
    j       .Lims_ret
.Lims_type: li a1, ITTY_ERR_TYPE
.Lims_err:  li a0, 0
.Lims_ret:
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.Lims_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_inp_mouse_state, . - itty_bi_inp_mouse_state

/* mouse_set_pos(x, y) -> null */
.section .text.itty_bi_inp_mouse_set_pos, "ax", @progbits
.global itty_bi_inp_mouse_set_pos
.type   itty_bi_inp_mouse_set_pos, @function
itty_bi_inp_mouse_set_pos:
    li      t0, 2
    bne     a3, t0, .Limsp_call
    lw      t1, 0(a2)
    lw      t2, 4(a2)
    or      t3, t1, t2
    andi    t3, t3, 1
    bnez    t3, .Limsp_type
    srai    a0, t1, 1
    srai    a1, t2, 1
    li      a7, BIOS_MOUSE_SET_POS
    ecall
    bltz    a0, .Limsp_dom
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Limsp_call: li a0, 0; li a1, ITTY_ERR_CALL; ret
.Limsp_type: li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Limsp_dom:  li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_inp_mouse_set_pos, . - itty_bi_inp_mouse_set_pos
