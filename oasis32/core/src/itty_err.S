/*
 * ============================================================================
 * Itty Core — Symbolic Error Name Lookup (`itty_err.S`)
 * ============================================================================
 * itty_err_name(a0 = err_code) -> a0 = NUL-terminated "ERR_*" cstr (or 0)
 * ============================================================================
 */

#include "itty_val.h"

.section .text.itty_err_name, "ax", @progbits
.global itty_err_name
.type   itty_err_name, @function
itty_err_name:
    li      t0, 1
    blt     a0, t0, .Lien_none
    li      t0, 9
    bgt     a0, t0, .Lien_none
    la      t1, _itty_err_names
    addi    a0, a0, -1
    slli    a0, a0, 2
    add     t1, t1, a0
    lw      a0, 0(t1)
    ret
.Lien_none:
    li      a0, 0
    ret
.size itty_err_name, . - itty_err_name

.section .rodata.itty_err_name, "a", @progbits
_str_el_1:  .asciz "ERR_LOAD"
_str_el_2:  .asciz "ERR_LEX"
_str_el_3:  .asciz "ERR_SYNTAX"
_str_el_4:  .asciz "ERR_NAME"
_str_el_5:  .asciz "ERR_TYPE"
_str_el_6:  .asciz "ERR_CALL"
_str_el_7:  .asciz "ERR_DOMAIN"
_str_el_8:  .asciz "ERR_RESOURCE"
_str_el_9:  .asciz "ERR_FAIL"
.balign 4
_itty_err_names:
    .word   _str_el_1
    .word   _str_el_2
    .word   _str_el_3
    .word   _str_el_4
    .word   _str_el_5
    .word   _str_el_6
    .word   _str_el_7
    .word   _str_el_8
    .word   _str_el_9
