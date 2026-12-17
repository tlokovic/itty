/*
 * ============================================================================
 * Itty Oasis32 Bindings — `dos` Module (`itty_mod_dos.S`)
 * ============================================================================
 * Cooperative DOS shell & UI bindings over `lib/dos/include/dos_abi.h`.
 *
 * Exports:
 *   yield()                           -> null
 *   set_gui_enabled(en)               -> null
 *   is_gui_enabled()                  -> bool
 *   console_clear()                   -> null
 *   set_busy_prompt(label)            -> null  (str | null)
 *   response_set_enabled(en, prompt)  -> null  (bool, str | null)
 *   response_read()                   -> str   (blocking; ERR_DOMAIN if off)
 *   response_try_read()               -> str | null (ERR_DOMAIN if off)
 *
 * ZERO `.bss` and ZERO `.data`.
 * ============================================================================
 */

#include "dos_abi.h"
#include "itty_vm.h"

.section .imod_hdr, "a", @progbits
.balign 4
.global _imod_hdr
_imod_hdr:
    .word   IMOD_MAGIC
    .half   ITTY_MOD_DOS
    .half   8
    .word   _imod_total_size
    .word   0                       /* init_off */
    .word   0                       /* state_size */
    .word   itty_bi_dos_yield - _imod_base
    .word   itty_bi_dos_set_gui_enabled - _imod_base
    .word   itty_bi_dos_is_gui_enabled - _imod_base
    .word   itty_bi_dos_console_clear - _imod_base
    .word   itty_bi_dos_set_busy_prompt - _imod_base
    .word   itty_bi_dos_response_set_enabled - _imod_base
    .word   itty_bi_dos_response_read - _imod_base
    .word   itty_bi_dos_response_try_read - _imod_base

#define DOS_PROMPT_BUF_SIZE     128

/* ----------------------------------------------------------------------------
 * Internal: _dos_expect_bool(a0 = val) -> (a0 = 0|1, a1 = ITTY_ERR_OK|ERR_TYPE)
 * ---------------------------------------------------------------------------- */
.section .text._dos_expect_bool, "ax", @progbits
.type   _dos_expect_bool, @function
_dos_expect_bool:
    li      t0, ITTY_VAL_FALSE
    beq     a0, t0, .Ldeb_false
    li      t0, ITTY_VAL_TRUE
    beq     a0, t0, .Ldeb_true
    li      a0, 0
    li      a1, ITTY_ERR_TYPE
    ret
.Ldeb_false:
    li      a0, 0
    li      a1, ITTY_ERR_OK
    ret
.Ldeb_true:
    li      a0, 1
    li      a1, ITTY_ERR_OK
    ret
.size _dos_expect_bool, . - _dos_expect_bool


/* ----------------------------------------------------------------------------
 * Internal: _dos_copy_opt_cstr(a0 = val, a1 = dst_128)
 *   -> (a0 = dst_128 or 0 if null, a1 = ITTY_ERR_OK | ERR_TYPE | ERR_DOMAIN)
 *   Accepts `null` (returns 0) or `Str` (no embedded NUL, len < 128).
 * ---------------------------------------------------------------------------- */
.section .text._dos_copy_opt_cstr, "ax", @progbits
.type   _dos_copy_opt_cstr, @function
_dos_copy_opt_cstr:
    li      t0, ITTY_VAL_NULL
    beq     a0, t0, .Ldcoc_null

    andi    t0, a0, ITTY_TAG_MASK
    li      t1, ITTY_TAG_OBJ
    bne     t0, t1, .Ldcoc_type
    lw      t0, ITTY_OBJ_OFF_HDR(a0)
    andi    t0, t0, ITTY_HDR_TYPE_MASK
    li      t1, ITTY_HDR_STR
    bne     t0, t1, .Ldcoc_type

    lw      t0, ITTY_STR_OFF_LEN(a0)
    srli    t0, t0, 1               /* len */
    li      t1, (DOS_PROMPT_BUF_SIZE - 1)
    bgtu    t0, t1, .Ldcoc_domain

    mv      t2, a1                  /* dst cur */
    beqz    t0, .Ldcoc_term
    lw      t1, ITTY_STR_OFF_BUF(a0)
    addi    t1, t1, ITTY_RAWBUF_OFF_DATA
    add     t3, t1, t0
.Ldcoc_cpy:
    lbu     t4, 0(t1)
    beqz    t4, .Ldcoc_domain       /* reject embedded NUL */
    sb      t4, 0(t2)
    addi    t1, t1, 1
    addi    t2, t2, 1
    bltu    t1, t3, .Ldcoc_cpy
.Ldcoc_term:
    sb      zero, 0(t2)
    mv      a0, a1
    li      a1, ITTY_ERR_OK
    ret
.Ldcoc_null:
    li      a0, 0
    li      a1, ITTY_ERR_OK
    ret
.Ldcoc_type:
    li      a0, 0
    li      a1, ITTY_ERR_TYPE
    ret
.Ldcoc_domain:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    ret
.size _dos_copy_opt_cstr, . - _dos_copy_opt_cstr


/* ----------------------------------------------------------------------------
 * Internal: _dos_make_str(a0 = vm, a1 = src_ptr, a2 = len) -> (a0 = str, a1 = err)
 * ---------------------------------------------------------------------------- */
.section .text._dos_make_str, "ax", @progbits
.type   _dos_make_str, @function
_dos_make_str:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    mv      s0, a1
    mv      s1, a2

    mv      a1, s1
    li      a2, 0
    lw      t0, VM_OFF_API_TABLE(a0)
    lw      t0, VM_API_OFF_STR_NEW(t0)
    jalr    ra, t0, 0
    bnez    a1, .Ldms_ret
    beqz    s1, .Ldms_ret

    lw      t0, ITTY_STR_OFF_BUF(a0)
    addi    t0, t0, ITTY_RAWBUF_OFF_DATA
    mv      t1, s0
    add     t2, s0, s1
.Ldms_cpy:
    lbu     t3, 0(t1)
    sb      t3, 0(t0)
    addi    t1, t1, 1
    addi    t0, t0, 1
    bltu    t1, t2, .Ldms_cpy
    li      a1, ITTY_ERR_OK
.Ldms_ret:
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _dos_make_str, . - _dos_make_str


/* ============================================================================
 * Exported Builtins
 * ============================================================================ */

/* yield() -> null */
.section .text.itty_bi_dos_yield, "ax", @progbits
.global itty_bi_dos_yield
.type   itty_bi_dos_yield, @function
itty_bi_dos_yield:
    bnez    a3, .Ldy_call
    li      a7, DOS_SYS_YIELD
    ecall
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Ldy_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_dos_yield, . - itty_bi_dos_yield


/* set_gui_enabled(en) -> null */
.section .text.itty_bi_dos_set_gui_enabled, "ax", @progbits
.global itty_bi_dos_set_gui_enabled
.type   itty_bi_dos_set_gui_enabled, @function
itty_bi_dos_set_gui_enabled:
    li      t0, 1
    bne     a3, t0, .Ldsg_call
    addi    sp, sp, -16
    sw      ra, 12(sp)
    lw      a0, 0(a2)
    call    _dos_expect_bool
    bnez    a1, .Ldsg_ret
    li      a7, DOS_SET_GUI_ENABLED
    ecall
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
.Ldsg_ret:
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Ldsg_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_dos_set_gui_enabled, . - itty_bi_dos_set_gui_enabled


/* is_gui_enabled() -> bool */
.section .text.itty_bi_dos_is_gui_enabled, "ax", @progbits
.global itty_bi_dos_is_gui_enabled
.type   itty_bi_dos_is_gui_enabled, @function
itty_bi_dos_is_gui_enabled:
    bnez    a3, .Ldig_call
    li      a7, DOS_GET_GUI_ENABLED
    ecall
    beqz    a0, .Ldig_false
    li      a0, ITTY_VAL_TRUE
    li      a1, ITTY_ERR_OK
    ret
.Ldig_false:
    li      a0, ITTY_VAL_FALSE
    li      a1, ITTY_ERR_OK
    ret
.Ldig_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_dos_is_gui_enabled, . - itty_bi_dos_is_gui_enabled


/* console_clear() -> null */
.section .text.itty_bi_dos_console_clear, "ax", @progbits
.global itty_bi_dos_console_clear
.type   itty_bi_dos_console_clear, @function
itty_bi_dos_console_clear:
    bnez    a3, .Ldcc_call
    li      a7, DOS_CONSOLE_CLEAR
    ecall
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    ret
.Ldcc_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_dos_console_clear, . - itty_bi_dos_console_clear


/* set_busy_prompt(label) -> null */
.section .text.itty_bi_dos_set_busy_prompt, "ax", @progbits
.global itty_bi_dos_set_busy_prompt
.type   itty_bi_dos_set_busy_prompt, @function
itty_bi_dos_set_busy_prompt:
    li      t0, 1
    bne     a3, t0, .Ldbp_call
    addi    sp, sp, -144            /* 0..127: cstr, 128..143: regs */
    sw      ra, 140(sp)
    lw      a0, 0(a2)
    mv      a1, sp
    call    _dos_copy_opt_cstr
    bnez    a1, .Ldbp_ret
    li      a7, DOS_UI_SET_BUSY_PROMPT
    ecall
    bltz    a0, .Ldbp_domain
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    j       .Ldbp_ret
.Ldbp_domain:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
.Ldbp_ret:
    lw      ra, 140(sp)
    addi    sp, sp, 144
    ret
.Ldbp_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_dos_set_busy_prompt, . - itty_bi_dos_set_busy_prompt


/* response_set_enabled(en, prompt) -> null */
.section .text.itty_bi_dos_response_set_enabled, "ax", @progbits
.global itty_bi_dos_response_set_enabled
.type   itty_bi_dos_response_set_enabled, @function
itty_bi_dos_response_set_enabled:
    li      t0, 2
    bne     a3, t0, .Ldrse_call
    addi    sp, sp, -144            /* 0..127: cstr, 128..143: regs */
    sw      ra, 140(sp)
    sw      s0, 136(sp)
    sw      s1, 132(sp)

    lw      s1, 4(a2)               /* prompt val */
    lw      a0, 0(a2)               /* en val */
    call    _dos_expect_bool
    bnez    a1, .Ldrse_ret
    mv      s0, a0                  /* en (0|1) */

    mv      a0, s1
    mv      a1, sp
    call    _dos_copy_opt_cstr
    bnez    a1, .Ldrse_ret

    mv      a1, a0                  /* prompt_cstr or 0 */
    mv      a0, s0                  /* en */
    li      a7, DOS_RESPONSE_SET_ENABLED
    ecall
    bltz    a0, .Ldrse_domain
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    j       .Ldrse_ret
.Ldrse_domain:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
.Ldrse_ret:
    lw      s1, 132(sp)
    lw      s0, 136(sp)
    lw      ra, 140(sp)
    addi    sp, sp, 144
    ret
.Ldrse_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_dos_response_set_enabled, . - itty_bi_dos_response_set_enabled


/* response_read() -> str */
.section .text.itty_bi_dos_response_read, "ax", @progbits
.global itty_bi_dos_response_read
.type   itty_bi_dos_response_read, @function
itty_bi_dos_response_read:
    bnez    a3, .Ldrr_call
    addi    sp, sp, -144
    sw      ra, 140(sp)
    sw      s0, 136(sp)
    mv      s0, a0                  /* vm */

    mv      a0, sp
    li      a1, DOS_PROMPT_BUF_SIZE
    li      a7, DOS_RESPONSE_READ
    ecall
    bltz    a0, .Ldrr_domain

    mv      a2, a0                  /* len */
    mv      a0, s0
    mv      a1, sp
    call    _dos_make_str
    j       .Ldrr_ret
.Ldrr_domain:
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
.Ldrr_ret:
    lw      s0, 136(sp)
    lw      ra, 140(sp)
    addi    sp, sp, 144
    ret
.Ldrr_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_dos_response_read, . - itty_bi_dos_response_read


/* response_try_read() -> str | null */
.section .text.itty_bi_dos_response_try_read, "ax", @progbits
.global itty_bi_dos_response_try_read
.type   itty_bi_dos_response_try_read, @function
itty_bi_dos_response_try_read:
    bnez    a3, .Ldtr_call
    addi    sp, sp, -144
    sw      ra, 140(sp)
    sw      s0, 136(sp)
    mv      s0, a0                  /* vm */

    mv      a0, sp
    li      a1, DOS_PROMPT_BUF_SIZE
    li      a7, DOS_RESPONSE_TRY_READ
    ecall
    bgez    a0, .Ldtr_got
    li      t0, ERR_EMPTY
    beq     a0, t0, .Ldtr_empty
    li      a0, 0
    li      a1, ITTY_ERR_DOMAIN
    j       .Ldtr_ret
.Ldtr_empty:
    li      a0, ITTY_VAL_NULL
    li      a1, ITTY_ERR_OK
    j       .Ldtr_ret
.Ldtr_got:
    mv      a2, a0
    mv      a0, s0
    mv      a1, sp
    call    _dos_make_str
.Ldtr_ret:
    lw      s0, 136(sp)
    lw      ra, 140(sp)
    addi    sp, sp, 144
    ret
.Ldtr_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_dos_response_try_read, . - itty_bi_dos_response_try_read
