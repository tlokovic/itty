/*
 * ============================================================================
 * Itty Compiler — Scratch Allocator, Symbol Table, Stdlib Names & ITBC Writer
 * ============================================================================
 */

#include "itty_comp.h"

/* ----------------------------------------------------------------------------
 * comp_scratch_alloc(a0 = comp, a1 = size_bytes) -> a0 = ptr (4B-aligned) or 0
 * ---------------------------------------------------------------------------- */
.section .text.comp_scratch_alloc, "ax", @progbits
.global comp_scratch_alloc
.type   comp_scratch_alloc, @function
comp_scratch_alloc:
    lw      t0, COMP_OFF_SCRATCH_CUR(a0)
    addi    t0, t0, 3
    andi    t0, t0, -4
    lw      t1, COMP_OFF_SCRATCH_END(a0)
    sub     t2, t1, t0
    bltu    t2, a1, .Lcsa_oom
    add     t3, t0, a1
    sw      t3, COMP_OFF_SCRATCH_CUR(a0)
    mv      a0, t0
    ret
.Lcsa_oom:
    li      a0, 0
    ret
.size comp_scratch_alloc, . - comp_scratch_alloc


/* ----------------------------------------------------------------------------
 * comp_intern_sym(a0 = comp, a1 = bytes_ptr, a2 = len)
 *   -> (a0 = sym_id, a1 = ITTY_ERR_OK | ITTY_ERR_RESOURCE)
 *   Interns a byte slice into the compiler's 64-bucket hash table.
 * ---------------------------------------------------------------------------- */
.section .text.comp_intern_sym, "ax", @progbits
.global comp_intern_sym
.type   comp_intern_sym, @function
comp_intern_sym:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    sw      s4,  8(sp)

    mv      s0, a0                  /* comp */
    mv      s1, a1                  /* bytes_ptr */
    mv      s2, a2                  /* len */

    /* FNV-1a-like simple hash: h = h * 31 + b */
    li      t0, 0
    mv      t1, s1
    add     t2, s1, s2
.Lsym_hash:
    bgeu    t1, t2, .Lsym_hash_done
    lbu     t3, 0(t1)
    slli    t4, t0, 5
    sub     t0, t4, t0
    add     t0, t0, t3
    addi    t1, t1, 1
    j       .Lsym_hash
.Lsym_hash_done:
    andi    s3, t0, (COMP_SYM_BUCKETS - 1)  /* bucket idx */

    /* Search bucket chain */
    lw      t0, COMP_OFF_SYM_BUCKETS(s0)
    slli    t1, s3, 1
    add     t0, t0, t1
    lhu     s4, 0(t0)               /* cur sym_id */
    lw      t5, COMP_OFF_SYMS(s0)

.Lsym_search:
    li      t1, COMP_NONE
    beq     s4, t1, .Lsym_insert
    slli    t1, s4, 3               /* * SYM_SIZE (8) */
    add     t1, t5, t1              /* &syms[s4] */
    lhu     t2, SYM_OFF_LEN(t1)
    bne     t2, s2, .Lsym_next

    /* Compare len bytes */
    lw      t3, SYM_OFF_PTR(t1)
    mv      t4, s1
    add     t6, s1, s2
.Lsym_cmp:
    bgeu    t4, t6, .Lsym_found
    lbu     a0, 0(t3)
    lbu     a1, 0(t4)
    bne     a0, a1, .Lsym_next
    addi    t3, t3, 1
    addi    t4, t4, 1
    j       .Lsym_cmp

.Lsym_found:
    mv      a0, s4
    li      a1, ITTY_ERR_OK
    j       .Lsym_ret

.Lsym_next:
    lhu     s4, SYM_OFF_NEXT(t1)
    j       .Lsym_search

.Lsym_insert:
    lw      s4, COMP_OFF_NUM_SYMS(s0)
    li      t0, COMP_MAX_SYMS
    bgeu    s4, t0, .Lsym_oom

    /* Copy bytes (+ NUL) into scratch pool */
    mv      a0, s0
    addi    a1, s2, 1
    call    comp_scratch_alloc
    beqz    a0, .Lsym_oom

    mv      t0, a0                  /* dst */
    mv      t1, s1                  /* src */
    add     t2, s1, s2
.Lsym_cpy:
    bgeu    t1, t2, .Lsym_cpy_done
    lbu     t3, 0(t1)
    sb      t3, 0(t0)
    addi    t0, t0, 1
    addi    t1, t1, 1
    j       .Lsym_cpy
.Lsym_cpy_done:
    sb      zero, 0(t0)

    /* Populate syms[s4] and prepend to bucket s3 */
    lw      t0, COMP_OFF_SYM_BUCKETS(s0)
    slli    t1, s3, 1
    add     t0, t0, t1
    lhu     t2, 0(t0)               /* old head */

    lw      t3, COMP_OFF_SYMS(s0)
    slli    t4, s4, 3
    add     t3, t3, t4
    sh      t2, SYM_OFF_NEXT(t3)
    sh      s2, SYM_OFF_LEN(t3)
    sw      a0, SYM_OFF_PTR(t3)

    sh      s4, 0(t0)               /* new head = s4 */
    addi    t4, s4, 1
    sw      t4, COMP_OFF_NUM_SYMS(s0)

    mv      a0, s4
    li      a1, ITTY_ERR_OK
    j       .Lsym_ret

.Lsym_oom:
    li      a0, 0
    li      a1, ITTY_ERR_RESOURCE
.Lsym_ret:
    lw      s4,  8(sp)
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size comp_intern_sym, . - comp_intern_sym


/* ----------------------------------------------------------------------------
 * comp_add_cint(a0 = comp, a1 = tagged_fixnum)
 *   -> (a0 = cint_idx, a1 = ITTY_ERR_OK | ITTY_ERR_RESOURCE)
 *   Deduplicates and appends a tagged fixnum to `comp->cints`. Leaf function.
 * ---------------------------------------------------------------------------- */
.section .text.comp_add_cint, "ax", @progbits
.global comp_add_cint
.type   comp_add_cint, @function
comp_add_cint:
    lw      t0, COMP_OFF_NUM_CINTS(a0)
    lw      t1, COMP_OFF_CINTS(a0)
    li      t2, 0
    mv      t3, t1
.Lcac_scan:
    bgeu    t2, t0, .Lcac_append
    lw      t4, 0(t3)
    beq     t4, a1, .Lcac_found
    addi    t2, t2, 1
    addi    t3, t3, 4
    j       .Lcac_scan
.Lcac_found:
    mv      a0, t2
    li      a1, ITTY_ERR_OK
    ret
.Lcac_append:
    li      t4, COMP_MAX_CINTS
    bgeu    t0, t4, .Lcac_oom
    sw      a1, 0(t3)
    addi    t4, t0, 1
    sw      t4, COMP_OFF_NUM_CINTS(a0)
    mv      a0, t0
    li      a1, ITTY_ERR_OK
    ret
.Lcac_oom:
    li      a0, 0
    li      a1, ITTY_ERR_RESOURCE
    ret
.size comp_add_cint, . - comp_add_cint


/* ----------------------------------------------------------------------------
 * comp_patch_const_int(a0 = comp, a1 = bc_ptr, a2 = raw_i32_val)
 *   -> a0 = ITTY_ERR_OK | ITTY_ERR_RESOURCE
 *   Patches a 3-byte placeholder slot with either [OP_CONST_I8, s8, OP_NOP]
 *   (when -128 <= val <= 127) or [OP_CONST_INT, idx_lo, idx_hi].
 * ---------------------------------------------------------------------------- */
.section .text.comp_patch_const_int, "ax", @progbits
.global comp_patch_const_int
.type   comp_patch_const_int, @function
comp_patch_const_int:
    li      t0, -128
    blt     a2, t0, .Lpci_pool
    li      t0, 127
    bgt     a2, t0, .Lpci_pool

    li      t0, OP_CONST_I8
    sb      t0, 0(a1)
    sb      a2, 1(a1)
    sb      zero, 2(a1)             /* OP_NOP */
    li      a0, ITTY_ERR_OK
    ret

.Lpci_pool:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    mv      s0, a1                  /* bc_ptr */
    slli    a1, a2, 1               /* tagged fixnum */
    call    comp_add_cint
    bnez    a1, .Lpci_err
    li      t0, OP_CONST_INT
    sb      t0, 0(s0)
    sb      a0, 1(s0)               /* u16 lo */
    srli    t1, a0, 8
    sb      t1, 2(s0)               /* u16 hi */
    li      a0, ITTY_ERR_OK
    j       .Lpci_ret
.Lpci_err:
    mv      a0, a1
.Lpci_ret:
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size comp_patch_const_int, . - comp_patch_const_int


/* ----------------------------------------------------------------------------
 * comp_lookup_const_tbl(a0 = tbl_ptr, a1 = name_ptr, a2 = name_len)
 *   -> (a0 = 1 if found else 0, a1 = raw_i32_val)
 *   Searches a packed constant table of `{ u8 len, char[len], u8 val_le[4] }`
 *   entries terminated by a 0 length byte. Pure leaf function.
 * ---------------------------------------------------------------------------- */
.section .text.comp_lookup_const_tbl, "ax", @progbits
.global comp_lookup_const_tbl
.type   comp_lookup_const_tbl, @function
comp_lookup_const_tbl:
.Lct_loop:
    lbu     t0, 0(a0)               /* entry len */
    beqz    t0, .Lct_miss
    addi    a0, a0, 1               /* entry name bytes */
    bne     t0, a2, .Lct_skip

    mv      t1, a0
    mv      t2, a1
    add     t3, a1, a2
.Lct_cmp:
    bgeu    t2, t3, .Lct_hit
    lbu     t4, 0(t1)
    lbu     t5, 0(t2)
    bne     t4, t5, .Lct_skip
    addi    t1, t1, 1
    addi    t2, t2, 1
    j       .Lct_cmp

.Lct_hit:
    add     t1, a0, t0              /* ptr to 4-byte LE value */
    lbu     a1, 0(t1)
    lbu     t2, 1(t1); slli t2, t2, 8;  or a1, a1, t2
    lbu     t2, 2(t1); slli t2, t2, 16; or a1, a1, t2
    lbu     t2, 3(t1); slli t2, t2, 24; or a1, a1, t2
    li      a0, 1
    ret

.Lct_skip:
    add     a0, a0, t0
    addi    a0, a0, 4
    j       .Lct_loop

.Lct_miss:
    li      a0, 0
    li      a1, 0
    ret
.size comp_lookup_const_tbl, . - comp_lookup_const_tbl


/* ----------------------------------------------------------------------------
 * comp_lookup_builtin_mod(a0 = ptr, a1 = len) -> a0 = IMP_KIND_* (0 if user)
 *   Matches single-word built-in module names against `_tbl_mod_names`.
 * ---------------------------------------------------------------------------- */
.section .text.comp_lookup_builtin_mod, "ax", @progbits
.global comp_lookup_builtin_mod
.type   comp_lookup_builtin_mod, @function
comp_lookup_builtin_mod:
    la      t0, _tbl_mod_names
    li      t1, 1                   /* IMP_KIND_STD = 1 */
.Llbm_loop:
    lbu     t2, 0(t0)
    beqz    t2, .Llbm_none
    addi    t0, t0, 1
    bne     t2, a1, .Llbm_skip
    mv      t3, t0
    mv      t4, a0
    add     t5, a0, a1
.Llbm_cmp:
    bgeu    t4, t5, .Llbm_hit
    lbu     a2, 0(t3)
    lbu     a3, 0(t4)
    bne     a2, a3, .Llbm_skip
    addi    t3, t3, 1
    addi    t4, t4, 1
    j       .Llbm_cmp
.Llbm_hit:
    mv      a0, t1
    ret
.Llbm_skip:
    add     t0, t0, t2
    addi    t1, t1, 1
    j       .Llbm_loop
.Llbm_none:
    li      a0, IMP_KIND_USER
    ret
.size comp_lookup_builtin_mod, . - comp_lookup_builtin_mod


/* ----------------------------------------------------------------------------
 * comp_lookup_stdlib(a0 = imp_kind, a1 = ptr, a2 = len)
 *   -> (a0 = STDLIB_SYM_BUILTIN (0) | STDLIB_SYM_INT (1) | -1, a1 = id_or_val)
 * ---------------------------------------------------------------------------- */
.section .text.comp_lookup_stdlib, "ax", @progbits
.global comp_lookup_stdlib
.type   comp_lookup_stdlib, @function
comp_lookup_stdlib:
    li      t0, IMP_KIND_STD
    beq     a0, t0, .Lls_std
    li      t0, IMP_KIND_OPFUNCS
    beq     a0, t0, .Lls_opfuncs
    li      t0, IMP_KIND_TIME
    beq     a0, t0, .Lls_time
    li      t0, IMP_KIND_FILE
    beq     a0, t0, .Lls_file
    li      t0, IMP_KIND_DOS
    beq     a0, t0, .Lls_dos
    li      t0, IMP_KIND_VIDEO
    beq     a0, t0, .Lls_gfx
    li      t0, IMP_KIND_INPUT
    beq     a0, t0, .Lls_input
    li      t0, IMP_KIND_KEYCODES
    beq     a0, t0, .Lls_keycodes
    li      t0, IMP_KIND_CP437
    beq     a0, t0, .Lls_cp437
    li      t0, IMP_KIND_AUDIO
    beq     a0, t0, .Lls_audio
    li      t0, IMP_KIND_LED
    beq     a0, t0, .Lls_led
    li      t0, IMP_KIND_SYS
    beq     a0, t0, .Lls_sys
    li      t0, IMP_KIND_SERIAL
    beq     a0, t0, .Lls_serial
    li      t0, IMP_KIND_DRAW
    beq     a0, t0, .Lls_draw
    li      t0, IMP_KIND_RAND
    beq     a0, t0, .Lls_rand
    j       .Lls_not_found
.Lls_std:
    la      t0, _tbl_std_names
    li      t1, ITTY_BI_ARGV
    li      t2, ITTY_BI_EQ
    j       .Lls_loop
.Lls_opfuncs:
    la      t0, _tbl_opfuncs_names
    li      t1, ITTY_BI_EQ
    li      t2, ITTY_BI_COUNT
    j       .Lls_loop
.Lls_time:
    la      t0, _tbl_time_names
    li      t1, ITTY_EXT_ID(ITTY_MOD_TIME, 0)
    li      t2, ITTY_EXT_ID(ITTY_MOD_TIME, 5)
    j       .Lls_loop
.Lls_file:
    /* First check compile-time integer constants */
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      a1,  8(sp)
    sw      a2,  4(sp)
    la      a0, _tbl_file_consts
    call    comp_lookup_const_tbl
    beqz    a0, .Lls_file_fn
    lw      ra, 12(sp)
    addi    sp, sp, 16
    li      a0, STDLIB_SYM_INT
    ret
.Lls_file_fn:
    lw      a2,  4(sp)
    lw      a1,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    la      t0, _tbl_file_names
    li      t1, ITTY_EXT_ID(ITTY_MOD_FILE, 0)
    li      t2, ITTY_EXT_ID(ITTY_MOD_FILE, 20)
    j       .Lls_loop
.Lls_dos:
    la      t0, _tbl_dos_names
    li      t1, ITTY_EXT_ID(ITTY_MOD_DOS, 0)
    li      t2, ITTY_EXT_ID(ITTY_MOD_DOS, 8)
    j       .Lls_loop
.Lls_gfx:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      a1,  8(sp)
    sw      a2,  4(sp)
    la      a0, _tbl_gfx_consts
    call    comp_lookup_const_tbl
    beqz    a0, .Lls_gfx_fn
    lw      ra, 12(sp)
    addi    sp, sp, 16
    li      a0, STDLIB_SYM_INT
    ret
.Lls_gfx_fn:
    lw      a2,  4(sp)
    lw      a1,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    la      t0, _tbl_gfx_names
    li      t1, ITTY_EXT_ID(ITTY_MOD_VIDEO, 0)
    li      t2, ITTY_EXT_ID(ITTY_MOD_VIDEO, 37)
    j       .Lls_loop

.Lls_input:
    la      t4, _tbl_input_consts
    la      t5, _tbl_input_names
    li      t1, ITTY_EXT_ID(ITTY_MOD_INPUT, 0)
    li      t2, ITTY_EXT_ID(ITTY_MOD_INPUT, 17)
    j       .Lls_const_and_fn
.Lls_keycodes:
    la      a0, _tbl_keycodes_consts
    j       .Lls_const_only
.Lls_cp437:
    la      a0, _tbl_cp437_consts
    j       .Lls_const_only
.Lls_audio:
    la      t0, _tbl_audio_names
    li      t1, ITTY_EXT_ID(ITTY_MOD_MISC, 0)
    li      t2, ITTY_EXT_ID(ITTY_MOD_MISC, 2)
    j       .Lls_loop
.Lls_led:
    la      t4, _tbl_led_consts
    la      t5, _tbl_led_names
    li      t1, ITTY_EXT_ID(ITTY_MOD_MISC, 2)
    li      t2, ITTY_EXT_ID(ITTY_MOD_MISC, 4)
    j       .Lls_const_and_fn
.Lls_sys:
    la      t0, _tbl_sys_names
    li      t1, ITTY_EXT_ID(ITTY_MOD_MISC, 4)
    li      t2, ITTY_EXT_ID(ITTY_MOD_MISC, 10)
    j       .Lls_loop
.Lls_rand:
    la      t0, _tbl_rand_names
    li      t1, ITTY_EXT_ID(ITTY_MOD_RAND, 0)
    li      t2, ITTY_EXT_ID(ITTY_MOD_RAND, 8)
    j       .Lls_loop
.Lls_serial:
    la      t4, _tbl_serial_consts
    la      t5, _tbl_serial_names
    li      t1, ITTY_EXT_ID(ITTY_MOD_MISC, 10)
    li      t2, ITTY_EXT_ID(ITTY_MOD_MISC, 19)
    j       .Lls_const_and_fn
.Lls_draw:
    la      t4, _tbl_draw_consts
    la      t5, _tbl_draw_names
    li      t1, ITTY_EXT_ID(ITTY_MOD_DRAW, 0)
    li      t2, ITTY_EXT_ID(ITTY_MOD_DRAW, 5)
    /* fall through to .Lls_const_and_fn */

.Lls_const_and_fn:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      a1, 24(sp)
    sw      a2, 20(sp)
    sw      t5, 16(sp)
    sw      t1, 12(sp)
    sw      t2,  8(sp)
    mv      a0, t4
    call    comp_lookup_const_tbl
    bnez    a0, .Lls_caf_hit
    lw      t2,  8(sp)
    lw      t1, 12(sp)
    lw      t0, 16(sp)
    lw      a2, 20(sp)
    lw      a1, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    j       .Lls_loop
.Lls_caf_hit:
    lw      ra, 28(sp)
    addi    sp, sp, 32
    li      a0, STDLIB_SYM_INT
    ret

.Lls_const_only:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    call    comp_lookup_const_tbl
    lw      ra, 12(sp)
    addi    sp, sp, 16
    beqz    a0, .Lls_not_found
    li      a0, STDLIB_SYM_INT
    ret

.Lls_loop:
    bgeu    t1, t2, .Lls_not_found
    lbu     t3, 0(t0)               /* entry length */
    addi    t0, t0, 1               /* entry bytes */
    bne     t3, a2, .Lls_skip

    /* Compare len bytes */
    mv      t4, t0
    mv      t5, a1
    add     t6, a1, a2
.Lls_cmp:
    bgeu    t5, t6, .Lls_hit
    lbu     a3, 0(t4)
    lbu     a4, 0(t5)
    bne     a3, a4, .Lls_skip
    addi    t4, t4, 1
    addi    t5, t5, 1
    j       .Lls_cmp

.Lls_hit:
    li      a0, STDLIB_SYM_BUILTIN
    mv      a1, t1
    ret

.Lls_skip:
    add     t0, t0, t3
    addi    t1, t1, 1
    j       .Lls_loop

.Lls_not_found:
    li      a0, -1
    li      a1, 0
    ret
.size comp_lookup_stdlib, . - comp_lookup_stdlib

/* Packed length-prefixed name tables matching ITTY_BI_* order in itty_bc.h */
.section .rodata.comp_stdlib_names, "a", @progbits
_tbl_mod_names:
    .byte 3; .ascii "std"           /* IMP_KIND_STD = 1 */
    .byte 7; .ascii "opfuncs"       /* IMP_KIND_OPFUNCS = 2 */
    .byte 4; .ascii "time"          /* IMP_KIND_TIME = 3 */
    .byte 4; .ascii "file"          /* IMP_KIND_FILE = 4 */
    .byte 3; .ascii "dos"           /* IMP_KIND_DOS = 5 */
    .byte 5; .ascii "video"         /* IMP_KIND_VIDEO = 6 */
    .byte 5; .ascii "input"         /* IMP_KIND_INPUT = 7 */
    .byte 8; .ascii "keycodes"      /* IMP_KIND_KEYCODES = 8 */
    .byte 5; .ascii "cp437"         /* IMP_KIND_CP437 = 9 */
    .byte 5; .ascii "audio"         /* IMP_KIND_AUDIO = 10 */
    .byte 3; .ascii "led"           /* IMP_KIND_LED = 11 */
    .byte 3; .ascii "sys"           /* IMP_KIND_SYS = 12 */
    .byte 6; .ascii "serial"        /* IMP_KIND_SERIAL = 13 */
    .byte 4; .ascii "draw"          /* IMP_KIND_DRAW = 14 */
    .byte 4; .ascii "rand"          /* IMP_KIND_RAND = 15 */
    .byte 0

_tbl_std_names:
    .byte 4; .ascii "argv"
    .byte 4; .ascii "exit"
    .byte 5; .ascii "print"
    .byte 6; .ascii "isnull"
    .byte 6; .ascii "isbool"
    .byte 5; .ascii "isint"
    .byte 5; .ascii "isstr"
    .byte 5; .ascii "isvec"
    .byte 5; .ascii "ismap"
    .byte 5; .ascii "isfun"
    .byte 6; .ascii "muldiv"
    .byte 4; .ascii "band"
    .byte 3; .ascii "bor"
    .byte 4; .ascii "bxor"
    .byte 4; .ascii "bnot"
    .byte 3; .ascii "shl"
    .byte 5; .ascii "shr_s"
    .byte 5; .ascii "shr_u"
    .byte 3; .ascii "str"
    .byte 4; .ascii "slen"
    .byte 5; .ascii "spush"
    .byte 4; .ascii "spop"
    .byte 4; .ascii "scat"
    .byte 3; .ascii "fmt"
    .byte 3; .ascii "vec"
    .byte 4; .ascii "vlen"
    .byte 5; .ascii "vpush"
    .byte 4; .ascii "vpop"
    .byte 3; .ascii "map"
    .byte 4; .ascii "mlen"
    .byte 4; .ascii "mhas"
    .byte 7; .ascii "mgetdef"
    .byte 4; .ascii "mdel"
    .byte 5; .ascii "mkeys"
    .byte 4; .ascii "fail"
    .byte 8; .ascii "sreserve"
    .byte 6; .ascii "sclear"
    .byte 8; .ascii "vreserve"
    .byte 6; .ascii "vclear"

_tbl_opfuncs_names:
    .byte 2; .ascii "eq"
    .byte 2; .ascii "ne"
    .byte 3; .ascii "and"
    .byte 2; .ascii "or"
    .byte 3; .ascii "not"
    .byte 3; .ascii "add"
    .byte 3; .ascii "sub"
    .byte 3; .ascii "mul"
    .byte 3; .ascii "div"
    .byte 3; .ascii "mod"
    .byte 3; .ascii "neg"
    .byte 2; .ascii "lt"
    .byte 2; .ascii "le"
    .byte 2; .ascii "gt"
    .byte 2; .ascii "ge"
    .byte 4; .ascii "sget"
    .byte 4; .ascii "sset"
    .byte 4; .ascii "vget"
    .byte 4; .ascii "vset"
    .byte 4; .ascii "mget"
    .byte 4; .ascii "mset"

_tbl_time_names:
    .byte 2; .ascii "ms"
    .byte 2; .ascii "us"
    .byte 7; .ascii "elapsed"
    .byte 8; .ascii "sleep_ms"
    .byte 8; .ascii "sleep_us"

_tbl_file_names:
    .byte 7;  .ascii "err_str"
    .byte 4;  .ascii "open"
    .byte 6;  .ascii "create"
    .byte 5;  .ascii "close"
    .byte 9;  .ascii "read_into"
    .byte 5;  .ascii "write"
    .byte 4;  .ascii "seek"
    .byte 4;  .ascii "tell"
    .byte 8;  .ascii "truncate"
    .byte 8;  .ascii "read_all"
    .byte 13; .ascii "read_all_into"
    .byte 9;  .ascii "write_all"
    .byte 10; .ascii "append_all"
    .byte 4;  .ascii "stat"
    .byte 7;  .ascii "listdir"
    .byte 5;  .ascii "mkdir"
    .byte 6;  .ascii "remove"
    .byte 4;  .ascii "move"
    .byte 6;  .ascii "getcwd"
    .byte 5;  .ascii "chdir"

_tbl_file_consts:
    .byte 8;  .ascii "SEEK_SET";      .4byte 0
    .byte 8;  .ascii "SEEK_CUR";      .4byte 1
    .byte 8;  .ascii "SEEK_END";      .4byte 2
    .byte 2;  .ascii "OK";            .4byte 0
    .byte 6;  .ascii "ERR_IO";        .4byte -1
    .byte 13; .ascii "ERR_NOT_FOUND"; .4byte -2
    .byte 10; .ascii "ERR_EXISTS";    .4byte -3
    .byte 10; .ascii "ERR_IS_DIR";    .4byte -4
    .byte 11; .ascii "ERR_NOT_DIR";   .4byte -5
    .byte 13; .ascii "ERR_NOT_EMPTY"; .4byte -6
    .byte 12; .ascii "ERR_NO_SPACE";  .4byte -7
    .byte 13; .ascii "ERR_READ_ONLY"; .4byte -8
    .byte 13; .ascii "ERR_NO_DEVICE"; .4byte -9
    .byte 12; .ascii "ERR_TOO_MANY";  .4byte -10
    .byte 8;  .ascii "ERR_BUSY";      .4byte -11
    .byte 10; .ascii "ERR_BAD_FD";    .4byte -12
    .byte 11; .ascii "ERR_INVALID";   .4byte -13
    .byte 0

_tbl_dos_names:
    .byte 5;  .ascii "yield"
    .byte 15; .ascii "set_gui_enabled"
    .byte 14; .ascii "is_gui_enabled"
    .byte 13; .ascii "console_clear"
    .byte 15; .ascii "set_busy_prompt"
    .byte 20; .ascii "response_set_enabled"
    .byte 13; .ascii "response_read"
    .byte 17; .ascii "response_try_read"

_tbl_gfx_names:
    .byte 11; .ascii "frame_count"
    .byte 10; .ascii "wait_vsync"
    .byte 8;  .ascii "get_ctrl"
    .byte 8;  .ascii "set_ctrl"
    .byte 8;  .ascii "fb_clear"
    .byte 14; .ascii "fb_write_range"
    .byte 13; .ascii "fb_read_range"
    .byte 13; .ascii "fb_write_rect"
    .byte 12; .ascii "fb_read_rect"
    .byte 16; .ascii "text_write_range"
    .byte 15; .ascii "text_read_range"
    .byte 15; .ascii "text_write_rect"
    .byte 14; .ascii "text_read_rect"
    .byte 16; .ascii "attr_write_range"
    .byte 15; .ascii "attr_read_range"
    .byte 15; .ascii "attr_write_rect"
    .byte 14; .ascii "attr_read_rect"
    .byte 10; .ascii "font_write"
    .byte 9;  .ascii "font_read"
    .byte 10; .ascii "font_reset"
    .byte 10; .ascii "text_clear"
    .byte 9;  .ascii "text_putc"
    .byte 9;  .ascii "text_puts"
    .byte 15; .ascii "text_set_cursor"
    .byte 15; .ascii "text_cursor_col"
    .byte 15; .ascii "text_cursor_row"
    .byte 21; .ascii "text_set_cursor_state"
    .byte 14; .ascii "text_scroll_up"
    .byte 16; .ascii "text_scroll_down"
    .byte 13; .ascii "text_set_attr"
    .byte 13; .ascii "text_get_attr"
    .byte 10; .ascii "sprite_set"
    .byte 11; .ascii "sprite_move"
    .byte 14; .ascii "sprite_disable"
    .byte 18; .ascii "sprite_disable_all"
    .byte 16; .ascii "sprite_pat_write"
    .byte 15; .ascii "sprite_pat_read"

_tbl_gfx_consts:
    .byte 5;  .ascii "WIDTH";                       .4byte 640
    .byte 6;  .ascii "HEIGHT";                      .4byte 480
    .byte 9;  .ascii "FB_STRIDE";                   .4byte 80
    .byte 7;  .ascii "FB_SIZE";                     .4byte 38400
    .byte 9;  .ascii "TEXT_COLS";                   .4byte 80
    .byte 9;  .ascii "TEXT_ROWS";                   .4byte 60
    .byte 9;  .ascii "TEXT_SIZE";                   .4byte 4800
    .byte 11; .ascii "FONT_GLYPHS";                 .4byte 256
    .byte 9;  .ascii "FONT_SIZE";                   .4byte 2048
    .byte 12; .ascii "SPRITE_SLOTS";                .4byte 16
    .byte 15; .ascii "SPRITE_PATTERNS";             .4byte 111
    .byte 15; .ascii "SPRITE_PAT_SIZE";             .4byte 64
    .byte 11; .ascii "ATTR_NORMAL";                 .4byte 0
    .byte 12; .ascii "ATTR_REVERSE";                .4byte 1
    .byte 13; .ascii "SPRITE_ENABLE";               .4byte 1
    .byte 12; .ascii "SPRITE_HFLIP";                .4byte 2
    .byte 12; .ascii "SPRITE_VFLIP";                .4byte 4
    .byte 18; .ascii "SPRITE_BEHIND_TEXT";          .4byte 8
    .byte 19; .ascii "SPRITE_BLEND_OPAQUE";         .4byte 0
    .byte 15; .ascii "SPRITE_BLEND_OR";             .4byte 16
    .byte 16; .ascii "SPRITE_BLEND_XOR";            .4byte 32
    .byte 14; .ascii "CTRL_LATCH_OAM";              .4byte 1
    .byte 19; .ascii "CTRL_DISABLE_BITMAP";         .4byte 2
    .byte 27; .ascii "CTRL_DISABLE_SPRITES_BEHIND"; .4byte 4
    .byte 17; .ascii "CTRL_DISABLE_TEXT";           .4byte 8
    .byte 26; .ascii "CTRL_DISABLE_SPRITES_FRONT";  .4byte 16
    .byte 0

_tbl_input_names:
    .byte 8;  .ascii "key_read"
    .byte 12; .ascii "key_try_read"
    .byte 9;  .ascii "key_flush"
    .byte 9;  .ascii "key_state"
    .byte 12; .ascii "key_to_ascii"
    .byte 14; .ascii "key_set_repeat"
    .byte 16; .ascii "key_repeat_delay"
    .byte 15; .ascii "key_repeat_rate"
    .byte 14; .ascii "mouse_pos_read"
    .byte 18; .ascii "mouse_pos_try_read"
    .byte 15; .ascii "mouse_pos_drain"
    .byte 15; .ascii "mouse_pos_flush"
    .byte 14; .ascii "mouse_btn_read"
    .byte 18; .ascii "mouse_btn_try_read"
    .byte 15; .ascii "mouse_btn_flush"
    .byte 11; .ascii "mouse_state"
    .byte 13; .ascii "mouse_set_pos"

_tbl_input_consts:
    .byte 9;  .ascii "MOD_LCTRL";        .4byte 0x01
    .byte 10; .ascii "MOD_LSHIFT";       .4byte 0x02
    .byte 8;  .ascii "MOD_LALT";         .4byte 0x04
    .byte 8;  .ascii "MOD_LGUI";         .4byte 0x08
    .byte 9;  .ascii "MOD_RCTRL";        .4byte 0x10
    .byte 10; .ascii "MOD_RSHIFT";       .4byte 0x20
    .byte 8;  .ascii "MOD_RALT";         .4byte 0x40
    .byte 8;  .ascii "MOD_RGUI";         .4byte 0x80
    .byte 14; .ascii "MOUSE_BTN_LEFT";   .4byte 1
    .byte 15; .ascii "MOUSE_BTN_RIGHT";  .4byte 2
    .byte 16; .ascii "MOUSE_BTN_MIDDLE"; .4byte 4
    .byte 15; .ascii "MOUSE_BTN_SIDE1";  .4byte 8
    .byte 15; .ascii "MOUSE_BTN_SIDE2";  .4byte 16
    .byte 0

_tbl_keycodes_consts:
    .byte 4;  .ascii "NONE";        .4byte 0x00
    .byte 1;  .ascii "A";           .4byte 0x04
    .byte 1;  .ascii "B";           .4byte 0x05
    .byte 1;  .ascii "C";           .4byte 0x06
    .byte 1;  .ascii "D";           .4byte 0x07
    .byte 1;  .ascii "E";           .4byte 0x08
    .byte 1;  .ascii "F";           .4byte 0x09
    .byte 1;  .ascii "G";           .4byte 0x0A
    .byte 1;  .ascii "H";           .4byte 0x0B
    .byte 1;  .ascii "I";           .4byte 0x0C
    .byte 1;  .ascii "J";           .4byte 0x0D
    .byte 1;  .ascii "K";           .4byte 0x0E
    .byte 1;  .ascii "L";           .4byte 0x0F
    .byte 1;  .ascii "M";           .4byte 0x10
    .byte 1;  .ascii "N";           .4byte 0x11
    .byte 1;  .ascii "O";           .4byte 0x12
    .byte 1;  .ascii "P";           .4byte 0x13
    .byte 1;  .ascii "Q";           .4byte 0x14
    .byte 1;  .ascii "R";           .4byte 0x15
    .byte 1;  .ascii "S";           .4byte 0x16
    .byte 1;  .ascii "T";           .4byte 0x17
    .byte 1;  .ascii "U";           .4byte 0x18
    .byte 1;  .ascii "V";           .4byte 0x19
    .byte 1;  .ascii "W";           .4byte 0x1A
    .byte 1;  .ascii "X";           .4byte 0x1B
    .byte 1;  .ascii "Y";           .4byte 0x1C
    .byte 1;  .ascii "Z";           .4byte 0x1D
    .byte 2;  .ascii "D1";          .4byte 0x1E
    .byte 2;  .ascii "D2";          .4byte 0x1F
    .byte 2;  .ascii "D3";          .4byte 0x20
    .byte 2;  .ascii "D4";          .4byte 0x21
    .byte 2;  .ascii "D5";          .4byte 0x22
    .byte 2;  .ascii "D6";          .4byte 0x23
    .byte 2;  .ascii "D7";          .4byte 0x24
    .byte 2;  .ascii "D8";          .4byte 0x25
    .byte 2;  .ascii "D9";          .4byte 0x26
    .byte 2;  .ascii "D0";          .4byte 0x27
    .byte 5;  .ascii "ENTER";       .4byte 0x28
    .byte 3;  .ascii "ESC";         .4byte 0x29
    .byte 9;  .ascii "BACKSPACE";   .4byte 0x2A
    .byte 3;  .ascii "TAB";         .4byte 0x2B
    .byte 5;  .ascii "SPACE";       .4byte 0x2C
    .byte 5;  .ascii "MINUS";       .4byte 0x2D
    .byte 5;  .ascii "EQUAL";       .4byte 0x2E
    .byte 8;  .ascii "LBRACKET";    .4byte 0x2F
    .byte 8;  .ascii "RBRACKET";    .4byte 0x30
    .byte 9;  .ascii "BACKSLASH";   .4byte 0x31
    .byte 10; .ascii "NONUS_HASH";  .4byte 0x32
    .byte 9;  .ascii "SEMICOLON";   .4byte 0x33
    .byte 10; .ascii "APOSTROPHE";  .4byte 0x34
    .byte 5;  .ascii "GRAVE";       .4byte 0x35
    .byte 5;  .ascii "COMMA";       .4byte 0x36
    .byte 3;  .ascii "DOT";         .4byte 0x37
    .byte 5;  .ascii "SLASH";       .4byte 0x38
    .byte 8;  .ascii "CAPSLOCK";    .4byte 0x39
    .byte 2;  .ascii "F1";          .4byte 0x3A
    .byte 2;  .ascii "F2";          .4byte 0x3B
    .byte 2;  .ascii "F3";          .4byte 0x3C
    .byte 2;  .ascii "F4";          .4byte 0x3D
    .byte 2;  .ascii "F5";          .4byte 0x3E
    .byte 2;  .ascii "F6";          .4byte 0x3F
    .byte 2;  .ascii "F7";          .4byte 0x40
    .byte 2;  .ascii "F8";          .4byte 0x41
    .byte 2;  .ascii "F9";          .4byte 0x42
    .byte 3;  .ascii "F10";         .4byte 0x43
    .byte 3;  .ascii "F11";         .4byte 0x44
    .byte 3;  .ascii "F12";         .4byte 0x45
    .byte 11; .ascii "PRINTSCREEN"; .4byte 0x46
    .byte 10; .ascii "SCROLLLOCK";  .4byte 0x47
    .byte 5;  .ascii "PAUSE";       .4byte 0x48
    .byte 6;  .ascii "INSERT";      .4byte 0x49
    .byte 4;  .ascii "HOME";        .4byte 0x4A
    .byte 6;  .ascii "PAGEUP";      .4byte 0x4B
    .byte 6;  .ascii "DELETE";      .4byte 0x4C
    .byte 3;  .ascii "END";         .4byte 0x4D
    .byte 8;  .ascii "PAGEDOWN";    .4byte 0x4E
    .byte 5;  .ascii "RIGHT";       .4byte 0x4F
    .byte 4;  .ascii "LEFT";        .4byte 0x50
    .byte 4;  .ascii "DOWN";        .4byte 0x51
    .byte 2;  .ascii "UP";          .4byte 0x52
    .byte 7;  .ascii "NUMLOCK";     .4byte 0x53
    .byte 9;  .ascii "KP_DIVIDE";   .4byte 0x54
    .byte 11; .ascii "KP_MULTIPLY"; .4byte 0x55
    .byte 8;  .ascii "KP_MINUS";    .4byte 0x56
    .byte 7;  .ascii "KP_PLUS";     .4byte 0x57
    .byte 8;  .ascii "KP_ENTER";    .4byte 0x58
    .byte 4;  .ascii "KP_1";        .4byte 0x59
    .byte 4;  .ascii "KP_2";        .4byte 0x5A
    .byte 4;  .ascii "KP_3";        .4byte 0x5B
    .byte 4;  .ascii "KP_4";        .4byte 0x5C
    .byte 4;  .ascii "KP_5";        .4byte 0x5D
    .byte 4;  .ascii "KP_6";        .4byte 0x5E
    .byte 4;  .ascii "KP_7";        .4byte 0x5F
    .byte 4;  .ascii "KP_8";        .4byte 0x60
    .byte 4;  .ascii "KP_9";        .4byte 0x61
    .byte 4;  .ascii "KP_0";        .4byte 0x62
    .byte 6;  .ascii "KP_DOT";      .4byte 0x63
    .byte 5;  .ascii "LCTRL";       .4byte 0xE0
    .byte 6;  .ascii "LSHIFT";      .4byte 0xE1
    .byte 4;  .ascii "LALT";        .4byte 0xE2
    .byte 4;  .ascii "LGUI";        .4byte 0xE3
    .byte 5;  .ascii "RCTRL";       .4byte 0xE4
    .byte 6;  .ascii "RSHIFT";      .4byte 0xE5
    .byte 4;  .ascii "RALT";        .4byte 0xE6
    .byte 4;  .ascii "RGUI";        .4byte 0xE7
    .byte 0

_tbl_cp437_consts:
    .byte 6;  .ascii "SMILEY";       .4byte 0x01
    .byte 10; .ascii "SMILEY_INV";   .4byte 0x02
    .byte 5;  .ascii "HEART";        .4byte 0x03
    .byte 7;  .ascii "DIAMOND";      .4byte 0x04
    .byte 4;  .ascii "CLUB";         .4byte 0x05
    .byte 5;  .ascii "SPADE";        .4byte 0x06
    .byte 6;  .ascii "BULLET";       .4byte 0x07
    .byte 4;  .ascii "NOTE";         .4byte 0x0D
    .byte 5;  .ascii "NOTES";        .4byte 0x0E
    .byte 9;  .ascii "TRI_RIGHT";    .4byte 0x10
    .byte 8;  .ascii "TRI_LEFT";     .4byte 0x11
    .byte 8;  .ascii "ARROW_UP";     .4byte 0x18
    .byte 10; .ascii "ARROW_DOWN";   .4byte 0x19
    .byte 11; .ascii "ARROW_RIGHT";  .4byte 0x1A
    .byte 10; .ascii "ARROW_LEFT";   .4byte 0x1B
    .byte 6;  .ascii "TRI_UP";       .4byte 0x1E
    .byte 8;  .ascii "TRI_DOWN";     .4byte 0x1F
    .byte 5;  .ascii "HOUSE";        .4byte 0x7F
    .byte 4;  .ascii "CENT";         .4byte 0x9B
    .byte 5;  .ascii "POUND";        .4byte 0x9C
    .byte 3;  .ascii "YEN";          .4byte 0x9D
    .byte 4;  .ascii "HALF";         .4byte 0xAB
    .byte 7;  .ascii "QUARTER";      .4byte 0xAC
    .byte 5;  .ascii "LAQUO";        .4byte 0xAE
    .byte 5;  .ascii "RAQUO";        .4byte 0xAF
    .byte 11; .ascii "SHADE_LIGHT";  .4byte 0xB0
    .byte 9;  .ascii "SHADE_MED";    .4byte 0xB1
    .byte 10; .ascii "SHADE_DARK";   .4byte 0xB2
    .byte 5;  .ascii "BOX_V";        .4byte 0xB3
    .byte 10; .ascii "BOX_T_LEFT";   .4byte 0xB4
    .byte 11; .ascii "DBOX_T_LEFT";  .4byte 0xB9
    .byte 6;  .ascii "DBOX_V";       .4byte 0xBA
    .byte 7;  .ascii "DBOX_TR";      .4byte 0xBB
    .byte 7;  .ascii "DBOX_BR";      .4byte 0xBC
    .byte 6;  .ascii "BOX_TR";       .4byte 0xBF
    .byte 6;  .ascii "BOX_BL";       .4byte 0xC0
    .byte 8;  .ascii "BOX_T_UP";     .4byte 0xC1
    .byte 10; .ascii "BOX_T_DOWN";   .4byte 0xC2
    .byte 11; .ascii "BOX_T_RIGHT";  .4byte 0xC3
    .byte 5;  .ascii "BOX_H";        .4byte 0xC4
    .byte 9;  .ascii "BOX_CROSS";    .4byte 0xC5
    .byte 7;  .ascii "DBOX_BL";      .4byte 0xC8
    .byte 7;  .ascii "DBOX_TL";      .4byte 0xC9
    .byte 9;  .ascii "DBOX_T_UP";    .4byte 0xCA
    .byte 11; .ascii "DBOX_T_DOWN";  .4byte 0xCB
    .byte 12; .ascii "DBOX_T_RIGHT"; .4byte 0xCC
    .byte 6;  .ascii "DBOX_H";       .4byte 0xCD
    .byte 10; .ascii "DBOX_CROSS";   .4byte 0xCE
    .byte 6;  .ascii "BOX_BR";       .4byte 0xD9
    .byte 6;  .ascii "BOX_TL";       .4byte 0xDA
    .byte 10; .ascii "BLOCK_FULL";   .4byte 0xDB
    .byte 11; .ascii "BLOCK_LOWER";  .4byte 0xDC
    .byte 10; .ascii "BLOCK_LEFT";   .4byte 0xDD
    .byte 11; .ascii "BLOCK_RIGHT";  .4byte 0xDE
    .byte 11; .ascii "BLOCK_UPPER";  .4byte 0xDF
    .byte 5;  .ascii "ALPHA";        .4byte 0xE0
    .byte 4;  .ascii "BETA";         .4byte 0xE1
    .byte 2;  .ascii "PI";           .4byte 0xE3
    .byte 5;  .ascii "SIGMA";        .4byte 0xE4
    .byte 2;  .ascii "MU";           .4byte 0xE6
    .byte 9;  .ascii "PLUSMINUS";    .4byte 0xF1
    .byte 2;  .ascii "GE";           .4byte 0xF2
    .byte 2;  .ascii "LE";           .4byte 0xF3
    .byte 6;  .ascii "DIVIDE";       .4byte 0xF6
    .byte 6;  .ascii "DEGREE";       .4byte 0xF8
    .byte 6;  .ascii "MIDDOT";       .4byte 0xFA
    .byte 4;  .ascii "SQRT";         .4byte 0xFB
    .byte 7;  .ascii "SQUARED";      .4byte 0xFD
    .byte 6;  .ascii "SQUARE";       .4byte 0xFE
    .byte 4;  .ascii "NBSP";         .4byte 0xFF
    .byte 0

_tbl_audio_names:
    .byte 4;  .ascii "tone"
    .byte 4;  .ascii "stop"

_tbl_led_names:
    .byte 5;  .ascii "write"
    .byte 4;  .ascii "read"

_tbl_led_consts:
    .byte 3;  .ascii "RED";          .4byte 0
    .byte 5;  .ascii "GREEN";        .4byte 1
    .byte 4;  .ascii "BLUE";         .4byte 2
    .byte 0

_tbl_sys_names:
    .byte 12; .ascii "bios_version"
    .byte 11; .ascii "dos_version"
    .byte 7;  .ascii "restart"
    .byte 2;  .ascii "gc"
    .byte 9;  .ascii "heap_free"
    .byte 9;  .ascii "heap_used"

_tbl_serial_names:
    .byte 9;  .ascii "read_byte"
    .byte 13; .ascii "try_read_byte"
    .byte 10; .ascii "write_byte"
    .byte 14; .ascii "try_write_byte"
    .byte 13; .ascii "try_read_into"
    .byte 5;  .ascii "write"
    .byte 9;  .ascii "try_write"
    .byte 9;  .ascii "get_stats"
    .byte 11; .ascii "reset_stats"

_tbl_serial_consts:
    .byte 4;  .ascii "BAUD";         .4byte 921600
    .byte 0

_tbl_draw_names:
    .byte 5;  .ascii "pixel"
    .byte 9;  .ascii "get_pixel"
    .byte 4;  .ascii "line"
    .byte 8;  .ascii "rectfill"
    .byte 7;  .ascii "trifill"

_tbl_draw_consts:
    .byte 9;  .ascii "COORD_MIN";    .4byte -16384
    .byte 9;  .ascii "COORD_MAX";    .4byte 16383
    .byte 9;  .ascii "PAT_BLACK";    .4byte 0x00
    .byte 9;  .ascii "PAT_WHITE";    .4byte 0xDB
    .byte 12; .ascii "PAT_DITHER25"; .4byte 0xB0
    .byte 12; .ascii "PAT_DITHER50"; .4byte 0xB1
    .byte 12; .ascii "PAT_DITHER75"; .4byte 0xB2
    .byte 0

_tbl_rand_names:
    .byte 3;  .ascii "new"
    .byte 7;  .ascii "entropy"
    .byte 4;  .ascii "next"
    .byte 11; .ascii "next_signed"
    .byte 5;  .ascii "range"
    .byte 4;  .ascii "bool"
    .byte 4;  .ascii "pick"
    .byte 7;  .ascii "shuffle"


/* ----------------------------------------------------------------------------
 * comp_serialize_itbc(a0 = comp) -> (a0 = total_size, a1 = ERR_OK | ERR_RESOURCE)
 *   Packs the final self-contained "ITBC" blob into `comp->out_buf`.
 * ---------------------------------------------------------------------------- */
.section .text.comp_serialize_itbc, "ax", @progbits
.global comp_serialize_itbc
.type   comp_serialize_itbc, @function
comp_serialize_itbc:
    addi    sp, sp, -48
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)
    sw      s3, 28(sp)
    sw      s4, 24(sp)
    sw      s5, 20(sp)
    sw      s6, 16(sp)
    sw      s7, 12(sp)

    mv      s0, a0                  /* comp */
    lw      s1, COMP_OFF_OUT_BUF(s0)

    /* Compute section offsets */
    li      s2, ITBC_HDR_SIZE                       /* mods_off (0x38) */
    lw      t0, COMP_OFF_NUM_POST(s0)
    slli    t0, t0, 4                               /* * ITBC_MOD_SIZE (16) */
    add     s3, s2, t0                              /* fns_off */

    lw      t0, COMP_OFF_NUM_FNS(s0)
    slli    t0, t0, 3
    add     s4, s3, t0                              /* cints_off */

    lw      t0, COMP_OFF_NUM_CINTS(s0)
    slli    t0, t0, 2                               /* * 4 */
    add     s5, s4, t0                              /* cstrs_off */

    lw      t0, COMP_OFF_NUM_CSTRS(s0)
    slli    t0, t0, 3
    add     s6, s5, t0                              /* str_data_off */

    lw      t0, COMP_OFF_STR_DATA_LEN(s0)
    add     t1, s6, t0
    addi    t1, t1, 3
    andi    s7, t1, -4                              /* code_off (4B-aligned) */

    lw      t0, COMP_OFF_CODE_LEN(s0)
    add     t1, s7, t0                              /* lines_off (byte stream) */
    lw      t3, COMP_OFF_LINE_LEN(s0)
    add     t4, t1, t3                              /* ext_mods_off (raw byte end) */
    lw      t5, COMP_OFF_NUM_EXT_MODS(s0)
    add     t6, t4, t5
    addi    t6, t6, 3
    andi    t6, t6, -4                              /* total_size (4B-aligned) */

    lw      t2, COMP_OFF_OUT_CAP(s0)
    bgtu    t6, t2, .Lser_oom

    /* Write 64-byte ITBC header */
    li      t0, ITBC_MAGIC
    sw      t0, ITBC_HDR_OFF_MAGIC(s1)
    sw      t6, ITBC_HDR_OFF_TOTAL_SIZE(s1)
    lw      t0, COMP_OFF_NUM_POST(s0)
    sw      t0, ITBC_HDR_OFF_NUM_MODS(s1)
    lw      t0, COMP_OFF_NUM_FNS(s0)
    sw      t0, ITBC_HDR_OFF_NUM_FNS(s1)
    lw      t0, COMP_OFF_NUM_CINTS(s0)
    sw      t0, ITBC_HDR_OFF_NUM_CINTS(s1)
    lw      t0, COMP_OFF_NUM_CSTRS(s0)
    sw      t0, ITBC_HDR_OFF_NUM_CSTRS(s1)
    sw      s2, ITBC_HDR_OFF_MODS_OFF(s1)
    sw      s3, ITBC_HDR_OFF_FNS_OFF(s1)
    sw      s4, ITBC_HDR_OFF_CINTS_OFF(s1)
    sw      s5, ITBC_HDR_OFF_CSTRS_OFF(s1)
    sw      s7, ITBC_HDR_OFF_CODE_OFF(s1)
    lw      t0, COMP_OFF_CODE_LEN(s0)
    sw      t0, ITBC_HDR_OFF_CODE_LEN(s1)
    sw      t1, ITBC_HDR_OFF_LINES_OFF(s1)
    sw      t3, ITBC_HDR_OFF_LINES_LEN(s1)
    sw      t5, ITBC_HDR_OFF_NUM_EXT_MODS(s1)
    beqz    t5, .Lser_no_ext
    sw      t4, ITBC_HDR_OFF_EXT_MODS_OFF(s1)
    /* Copy ext_mod_ids[0..num_ext_mods-1] at out_buf + ext_mods_off */
    add     t0, s1, t4                              /* dst */
    addi    t2, s0, COMP_OFF_EXT_MODS               /* src */
    add     t6, t0, t5                              /* dst_end */
.Lser_ext_cpy:
    lbu     a0, 0(t2)
    sb      a0, 0(t0)
    addi    t2, t2, 1
    addi    t0, t0, 1
    bltu    t0, t6, .Lser_ext_cpy
    j       .Lser_ext_done
.Lser_no_ext:
    sw      zero, ITBC_HDR_OFF_EXT_MODS_OFF(s1)
.Lser_ext_done:

    /* 1. Emit ModMeta[] (16 B each) in DFS post-order */
    add     t2, s1, s2              /* dst */
    lw      t3, COMP_OFF_POST_ORDER(s0)
    lw      t4, COMP_OFF_NUM_POST(s0)
    lw      t5, COMP_OFF_MODS(s0)
    li      t6, 0
.Lser_mods:
    bgeu    t6, t4, .Lser_fns
    slli    a0, t6, 1
    add     a0, t3, a0
    lhu     a0, 0(a0)               /* mod_idx */
    li      a1, CMOD_SIZE
    mul     a0, a0, a1
    add     a0, t5, a0              /* &mods[mod_idx] */
    lw      a1, CMOD_OFF_ENTRY_IP(a0)
    lw      a2, CMOD_OFF_CODE_END_IP(a0)
    lhu     a3, CMOD_OFF_VAR_COUNT(a0)
    lw      a4, CMOD_OFF_PATH_STR_OFF(a0)
    add     a4, a4, s6              /* relocate path_off relative to blob_base */
    sw      a1, ITBC_MOD_OFF_ENTRY_IP(t2)
    sw      a2, ITBC_MOD_OFF_CODE_END_IP(t2)
    sw      a3, ITBC_MOD_OFF_VAR_COUNT(t2)
    sw      a4, ITBC_MOD_OFF_PATH_OFF(t2)
    addi    t2, t2, ITBC_MOD_SIZE
    addi    t6, t6, 1
    j       .Lser_mods

    /* 2. Copy FnMeta[] */
.Lser_fns:
    add     t2, s1, s3
    lw      t3, COMP_OFF_FNS(s0)
    lw      t4, COMP_OFF_NUM_FNS(s0)
    slli    t4, t4, 3
    add     t5, t3, t4
.Lser_fn_loop:
    bgeu    t3, t5, .Lser_cints
    lw      a0, 0(t3)
    sw      a0, 0(t2)
    addi    t3, t3, 4
    addi    t2, t2, 4
    j       .Lser_fn_loop

    /* 3. Copy const_ints[] */
.Lser_cints:
    add     t2, s1, s4
    lw      t3, COMP_OFF_CINTS(s0)
    lw      t4, COMP_OFF_NUM_CINTS(s0)
    slli    t4, t4, 2
    add     t5, t3, t4
.Lser_ci_loop:
    bgeu    t3, t5, .Lser_cstrs
    lw      a0, 0(t3)
    sw      a0, 0(t2)
    addi    t3, t3, 4
    addi    t2, t2, 4
    j       .Lser_ci_loop

    /* 4. Copy StrMeta[] (relocating data_off by +str_data_off s6) */
.Lser_cstrs:
    add     t2, s1, s5
    lw      t3, COMP_OFF_CSTRS(s0)
    lw      t4, COMP_OFF_NUM_CSTRS(s0)
    slli    t4, t4, 3
    add     t5, t3, t4
.Lser_cs_loop:
    bgeu    t3, t5, .Lser_sdata
    lw      a0, ITBC_STR_OFF_DATA_OFF(t3)
    add     a0, a0, s6
    lw      a1, ITBC_STR_OFF_LEN(t3)
    sw      a0, ITBC_STR_OFF_DATA_OFF(t2)
    sw      a1, ITBC_STR_OFF_LEN(t2)
    addi    t3, t3, ITBC_STR_SIZE
    addi    t2, t2, ITBC_STR_SIZE
    j       .Lser_cs_loop

    /* 5. Copy raw string bytes */
.Lser_sdata:
    add     t2, s1, s6
    lw      t3, COMP_OFF_STR_DATA(s0)
    lw      t4, COMP_OFF_STR_DATA_LEN(s0)
    add     t5, t3, t4
.Lser_sd_loop:
    bgeu    t3, t5, .Lser_code
    lbu     a0, 0(t3)
    sb      a0, 0(t2)
    addi    t3, t3, 1
    addi    t2, t2, 1
    j       .Lser_sd_loop

    /* 6. Copy bytecode */
.Lser_code:
    add     t2, s1, s7
    lw      t3, COMP_OFF_CODE_BUF(s0)
    lw      t4, COMP_OFF_CODE_LEN(s0)
    add     t5, t3, t4
.Lser_cd_loop:
    bgeu    t3, t5, .Lser_lines
    lbu     a0, 0(t3)
    sb      a0, 0(t2)
    addi    t3, t3, 1
    addi    t2, t2, 1
    j       .Lser_cd_loop

    /* 7. Copy delta line table immediately after bytecode */
.Lser_lines:
    lw      t3, COMP_OFF_LINE_BUF(s0)
    lw      t4, COMP_OFF_LINE_LEN(s0)
    add     t5, t3, t4
.Lser_ln_loop:
    bgeu    t3, t5, .Lser_ok
    lbu     a0, 0(t3)
    sb      a0, 0(t2)
    addi    t3, t3, 1
    addi    t2, t2, 1
    j       .Lser_ln_loop

.Lser_ok:
    lw      a0, ITBC_HDR_OFF_TOTAL_SIZE(s1)
    li      a1, ITTY_ERR_OK
    j       .Lser_ret

.Lser_oom:
    li      a0, 0
    li      a1, ITTY_ERR_RESOURCE

.Lser_ret:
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
.size comp_serialize_itbc, . - comp_serialize_itbc
