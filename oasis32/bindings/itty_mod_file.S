/*
 * ============================================================================
 * Itty Oasis32 Bindings — Portable `file` Module (`itty_mod_file.S`)
 * ============================================================================
 * OAFS-native binary file, directory, and CWD bindings backed by `lib/oafs`,
 * `lib/path`, `BIOS_DISK_STATUS`, and `DOS_GET_CWD`/`DOS_SET_CWD`.
 *
 * ZERO `.bss` so `itty_vm_stub` remains `.bss`-free for appended `"ITBC"`.
 * ============================================================================
 */

#include "abi/devices.h"
#include "dos_abi.h"
#include "oafs.h"
#include "path.h"
#include "itty_vm.h"

#define FILE_SEEK_SET           0
#define FILE_SEEK_CUR           1
#define FILE_SEEK_END           2

#define FILE_OK                 0
#define FILE_ERR_IO             (-1)
#define FILE_ERR_NOT_FOUND      (-2)
#define FILE_ERR_EXISTS         (-3)
#define FILE_ERR_IS_DIR         (-4)
#define FILE_ERR_NOT_DIR        (-5)
#define FILE_ERR_NOT_EMPTY      (-6)
#define FILE_ERR_NO_SPACE       (-7)
#define FILE_ERR_READ_ONLY      (-8)
#define FILE_ERR_NO_DEVICE      (-9)
#define FILE_ERR_TOO_MANY       (-10)
#define FILE_ERR_BUSY           (-11)
#define FILE_ERR_BAD_FD         (-12)
#define FILE_ERR_INVALID        (-13)

#define FILE_MAX_FDS            16
#define FSLOT_OFF_FILE          0       /* 16 B oafs_file */
#define FSLOT_OFF_HEAD_LBA      12      /* oafs_file.head_lba */
#define FSLOT_OFF_GEN           16      /* u32 generation (1..0x03FFFFFF) */
#define FSLOT_OFF_ACTIVE        20      /* u32 0 or 1 */
#define FSLOT_SIZE              24
#define FILE_GEN_MASK           0x03FFFFFF

/* Pre-heap zeroed module state layout (carved by itty_vm_load_imods) */
#define FSTATE_OFF_READY        0
#define FSTATE_OFF_DISK         4
#define FSTATE_OFF_SLOTS        (4 + OAFS_DISK_SIZE)
#define FILE_STATE_SIZE         (FSTATE_OFF_SLOTS + FILE_MAX_FDS * FSLOT_SIZE)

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
    .half   ITTY_MOD_FILE
    .half   20
    .word   _imod_total_size
    .word   itty_mod_file_init - _imod_base
    .word   FILE_STATE_SIZE
    .word   itty_bi_file_err_str - _imod_base
    .word   itty_bi_file_open - _imod_base
    .word   itty_bi_file_create - _imod_base
    .word   itty_bi_file_close - _imod_base
    .word   itty_bi_file_read_into - _imod_base
    .word   itty_bi_file_write - _imod_base
    .word   itty_bi_file_seek - _imod_base
    .word   itty_bi_file_tell - _imod_base
    .word   itty_bi_file_truncate - _imod_base
    .word   itty_bi_file_read_all - _imod_base
    .word   itty_bi_file_read_all_into - _imod_base
    .word   itty_bi_file_write_all - _imod_base
    .word   itty_bi_file_append_all - _imod_base
    .word   itty_bi_file_stat - _imod_base
    .word   itty_bi_file_listdir - _imod_base
    .word   itty_bi_file_mkdir - _imod_base
    .word   itty_bi_file_remove - _imod_base
    .word   itty_bi_file_move - _imod_base
    .word   itty_bi_file_getcwd - _imod_base
    .word   itty_bi_file_chdir - _imod_base

/* ----------------------------------------------------------------------------
 * Module State Pointer (4 B in `.data`; actual 1428 B state is carved pre-heap)
 * ---------------------------------------------------------------------------- */
.section .data.itty_mod_file, "aw", @progbits
.balign 4
g_file_state_ptr:   .word 0

/* ----------------------------------------------------------------------------
 * Error Strings Table
 * ---------------------------------------------------------------------------- */
.section .rodata.itty_mod_file, "a", @progbits
_fstr_ok:           .asciz "ok"
_fstr_io:           .asciz "I/O error"
_fstr_not_found:    .asciz "not found"
_fstr_exists:       .asciz "already exists"
_fstr_is_dir:       .asciz "is a directory"
_fstr_not_dir:      .asciz "not a directory"
_fstr_not_empty:    .asciz "directory not empty"
_fstr_no_space:     .asciz "no space left"
_fstr_read_only:    .asciz "read-only"
_fstr_no_device:    .asciz "no device"
_fstr_too_many:     .asciz "too many open files"
_fstr_busy:         .asciz "resource busy"
_fstr_bad_fd:       .asciz "bad file descriptor"
_fstr_invalid:      .asciz "invalid argument"
_fstr_unknown:      .asciz "unknown error"
_fstr_root:         .asciz "/"
_fstr_is_dir_key:   .ascii "is_dir"
_fstr_size_key:     .ascii "size"

.balign 4
_fstr_err_tbl:
    .word   _fstr_ok - _imod_base            /*  0 */
    .word   _fstr_io - _imod_base            /* -1 */
    .word   _fstr_not_found - _imod_base     /* -2 */
    .word   _fstr_exists - _imod_base        /* -3 */
    .word   _fstr_is_dir - _imod_base        /* -4 */
    .word   _fstr_not_dir - _imod_base       /* -5 */
    .word   _fstr_not_empty - _imod_base     /* -6 */
    .word   _fstr_no_space - _imod_base      /* -7 */
    .word   _fstr_read_only - _imod_base     /* -8 */
    .word   _fstr_no_device - _imod_base     /* -9 */
    .word   _fstr_too_many - _imod_base      /* -10 */
    .word   _fstr_busy - _imod_base          /* -11 */
    .word   _fstr_bad_fd - _imod_base        /* -12 */
    .word   _fstr_invalid - _imod_base       /* -13 */


/* ============================================================================
 * Lifecycle & Internal Helpers
 * ============================================================================ */

/* ----------------------------------------------------------------------------
 * itty_mod_file_init(a0 = vm, a1 = state_ptr) — bind state & reset FD slots
 * ---------------------------------------------------------------------------- */
.section .text.itty_mod_file_init, "ax", @progbits
.global itty_mod_file_init
.type   itty_mod_file_init, @function
itty_mod_file_init:
    la      t0, g_file_state_ptr
    sw      a1, 0(t0)
_file_reset_state:
    la      t0, g_file_state_ptr
    lw      t0, 0(t0)
    sw      zero, FSTATE_OFF_READY(t0)
    li      t3, FSTATE_OFF_SLOTS
    add     t0, t0, t3
    li      t1, FILE_MAX_FDS
    li      t4, FILE_GEN_MASK
.Lmfi_loop:
    sw      zero, FSLOT_OFF_ACTIVE(t0)
    lw      t2, FSLOT_OFF_GEN(t0)
    addi    t2, t2, 1
    and     t2, t2, t4
    bnez    t2, 1f
    li      t2, 1
1:
    sw      t2, FSLOT_OFF_GEN(t0)
    addi    t0, t0, FSLOT_SIZE
    addi    t1, t1, -1
    bnez    t1, .Lmfi_loop
    ret
.size itty_mod_file_init, . - itty_mod_file_init


/* ----------------------------------------------------------------------------
 * _file_map_oafs_err(a0 = err) -> a0 = FILE_ERR_*
 * ---------------------------------------------------------------------------- */
.section .text._file_map_oafs_err, "ax", @progbits
.type   _file_map_oafs_err, @function
_file_map_oafs_err:
    bgez    a0, .Lfme_ok
    li      t0, OAFS_ERR_NOT_FOUND
    beq     a0, t0, .Lfme_nf
    li      t0, OAFS_ERR_EXISTS
    beq     a0, t0, .Lfme_ex
    li      t0, OAFS_ERR_NO_SPACE
    beq     a0, t0, .Lfme_ns
    li      t0, OAFS_ERR_NOT_EMPTY
    beq     a0, t0, .Lfme_ne
    li      t0, OAFS_ERR_READ_ONLY
    beq     a0, t0, .Lfme_ro
    li      t0, ERR_NO_DEVICE
    beq     a0, t0, .Lfme_nd
    li      t0, ERR_INVALID_ARG
    beq     a0, t0, .Lfme_inv
    li      t0, PATH_ERR_TOO_LONG
    beq     a0, t0, .Lfme_inv
    li      a0, FILE_ERR_IO
    ret
.Lfme_ok:   li a0, FILE_OK; ret
.Lfme_nf:   li a0, FILE_ERR_NOT_FOUND; ret
.Lfme_ex:   li a0, FILE_ERR_EXISTS; ret
.Lfme_ns:   li a0, FILE_ERR_NO_SPACE; ret
.Lfme_ne:   li a0, FILE_ERR_NOT_EMPTY; ret
.Lfme_ro:   li a0, FILE_ERR_READ_ONLY; ret
.Lfme_nd:   li a0, FILE_ERR_NO_DEVICE; ret
.Lfme_inv:  li a0, FILE_ERR_INVALID; ret
.size _file_map_oafs_err, . - _file_map_oafs_err


/* ----------------------------------------------------------------------------
 * _file_ensure_disk() -> a0 = FILE_OK | <0
 *   Checks BIOS_DISK_STATUS; invalidates all FDs on removal; lazily opens OAFS.
 * ---------------------------------------------------------------------------- */
.section .text._file_ensure_disk, "ax", @progbits
.type   _file_ensure_disk, @function
_file_ensure_disk:
    addi    sp, sp, -16
    sw      ra, 12(sp)

    li      a7, BIOS_DISK_STATUS
    ecall
    andi    t0, a0, DISK_STATUS_READY
    beqz    t0, .Lfed_removed

    la      t1, g_file_state_ptr
    lw      t1, 0(t1)
    lw      t2, FSTATE_OFF_READY(t1)
    bnez    t2, .Lfed_ok

    addi    a0, t1, FSTATE_OFF_DISK
    li      a1, DOS_USER_FS_SUPER_LBA
    call    oafs_disk_open
    bltz    a0, .Lfed_err

    la      t1, g_file_state_ptr
    lw      t1, 0(t1)
    li      t2, 1
    sw      t2, FSTATE_OFF_READY(t1)
.Lfed_ok:
    li      a0, FILE_OK
    j       .Lfed_ret

.Lfed_removed:
    call    _file_reset_state
    li      a0, FILE_ERR_NO_DEVICE
    j       .Lfed_ret

.Lfed_err:
    call    _file_map_oafs_err
.Lfed_ret:
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _file_ensure_disk, . - _file_ensure_disk


/* ----------------------------------------------------------------------------
 * _file_is_str(a0 = val) -> a0 = 1 if Str else 0 (leaf)
 * ---------------------------------------------------------------------------- */
.section .text._file_is_str, "ax", @progbits
.type   _file_is_str, @function
_file_is_str:
    andi    t0, a0, ITTY_TAG_MASK
    li      t1, ITTY_TAG_OBJ
    bne     t0, t1, .Lfis_no
    lw      t0, ITTY_OBJ_OFF_HDR(a0)
    andi    t0, t0, ITTY_HDR_TYPE_MASK
    li      t1, ITTY_HDR_STR
    bne     t0, t1, .Lfis_no
    li      a0, 1
    ret
.Lfis_no:
    li      a0, 0
    ret
.size _file_is_str, . - _file_is_str


/* ----------------------------------------------------------------------------
 * _file_make_str(a0 = vm, a1 = src_ptr, a2 = len) -> (a0 = str_val, a1 = err)
 * ---------------------------------------------------------------------------- */
.section .text._file_make_str, "ax", @progbits
.type   _file_make_str, @function
_file_make_str:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    mv      s0, a1                  /* src_ptr */
    mv      s1, a2                  /* len */

    mv      a1, s1
    li      a2, 0
    VM_API_CALL VM_API_OFF_STR_NEW
    bnez    a1, .Lfms_ret
    beqz    s1, .Lfms_ret

    lw      t0, ITTY_STR_OFF_BUF(a0)
    addi    t0, t0, ITTY_RAWBUF_OFF_DATA
    mv      t1, s0
    add     t2, s0, s1
.Lfms_cpy:
    lbu     t3, 0(t1)
    sb      t3, 0(t0)
    addi    t1, t1, 1
    addi    t0, t0, 1
    bltu    t1, t2, .Lfms_cpy
    li      a1, ITTY_ERR_OK
.Lfms_ret:
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _file_make_str, . - _file_make_str


/* ----------------------------------------------------------------------------
 * _file_lookup_fd(a0 = raw_fd) -> a0 = slot_ptr or 0 (leaf)
 * ---------------------------------------------------------------------------- */
.section .text._file_lookup_fd, "ax", @progbits
.type   _file_lookup_fd, @function
_file_lookup_fd:
    bltz    a0, .Lflf_bad
    andi    t0, a0, 0xF             /* slot idx 0..15 */
    srli    t1, a0, 4               /* expected gen */
    li      t2, FSLOT_SIZE
    mul     t0, t0, t2
    la      t2, g_file_state_ptr
    lw      t2, 0(t2)
    li      t3, FSTATE_OFF_SLOTS
    add     t2, t2, t3
    add     t0, t2, t0
    lw      t3, FSLOT_OFF_ACTIVE(t0)
    beqz    t3, .Lflf_bad
    lw      t3, FSLOT_OFF_GEN(t0)
    bne     t3, t1, .Lflf_bad
    mv      a0, t0
    ret
.Lflf_bad:
    li      a0, 0
    ret
.size _file_lookup_fd, . - _file_lookup_fd


/* ----------------------------------------------------------------------------
 * _file_alloc_slot() -> (a0 = idx or -1, a1 = slot_ptr) (leaf)
 * ---------------------------------------------------------------------------- */
.section .text._file_alloc_slot, "ax", @progbits
.type   _file_alloc_slot, @function
_file_alloc_slot:
    la      t0, g_file_state_ptr
    lw      t0, 0(t0)
    li      t1, FSTATE_OFF_SLOTS
    add     t0, t0, t1
    li      t1, 0
    li      t2, FILE_MAX_FDS
.Lfas_loop:
    lw      t3, FSLOT_OFF_ACTIVE(t0)
    beqz    t3, .Lfas_hit
    addi    t0, t0, FSLOT_SIZE
    addi    t1, t1, 1
    bltu    t1, t2, .Lfas_loop
    li      a0, -1
    li      a1, 0
    ret
.Lfas_hit:
    mv      a0, t1
    mv      a1, t0
    ret
.size _file_alloc_slot, . - _file_alloc_slot


/* ----------------------------------------------------------------------------
 * _file_has_alias(a0 = head_lba, a1 = skip_slot_ptr) -> a0 = 1 or 0 (leaf)
 * ---------------------------------------------------------------------------- */
.section .text._file_has_alias, "ax", @progbits
.type   _file_has_alias, @function
_file_has_alias:
    la      t0, g_file_state_ptr
    lw      t0, 0(t0)
    li      t1, FSTATE_OFF_SLOTS
    add     t0, t0, t1
    li      t1, FILE_MAX_FDS
.Lfha_loop:
    beq     t0, a1, .Lfha_next
    lw      t2, FSLOT_OFF_ACTIVE(t0)
    beqz    t2, .Lfha_next
    lw      t2, FSLOT_OFF_HEAD_LBA(t0)
    beq     t2, a0, .Lfha_yes
.Lfha_next:
    addi    t0, t0, FSLOT_SIZE
    addi    t1, t1, -1
    bnez    t1, .Lfha_loop
    li      a0, 0
    ret
.Lfha_yes:
    li      a0, 1
    ret
.size _file_has_alias, . - _file_has_alias


/* ----------------------------------------------------------------------------
 * _file_str_to_abs_path(a0 = str_val, a1 = dst_abs_256) -> a0 = FILE_OK | <0
 *   Validates non-empty, no embedded NUL, <= PATH_MAX, resolves against CWD.
 * ---------------------------------------------------------------------------- */
.section .text._file_str_to_abs_path, "ax", @progbits
.type   _file_str_to_abs_path, @function
_file_str_to_abs_path:
    addi    sp, sp, -528            /* 0..255: raw_path, 256..511: cwd, 512..527: regs */
    sw      ra, 524(sp)
    sw      s0, 520(sp)

    mv      s0, a1                  /* dst_abs_256 */
    lw      t0, ITTY_STR_OFF_LEN(a0)
    srli    t0, t0, 1               /* len */
    beqz    t0, .Lfsp_inv
    li      t1, PATH_MAX
    bgtu    t0, t1, .Lfsp_inv

    lw      t1, ITTY_STR_OFF_BUF(a0)
    addi    t1, t1, ITTY_RAWBUF_OFF_DATA
    add     t2, t1, t0
    mv      t3, sp
.Lfsp_cpy:
    lbu     t4, 0(t1)
    beqz    t4, .Lfsp_inv           /* embedded NUL */
    sb      t4, 0(t3)
    addi    t1, t1, 1
    addi    t3, t3, 1
    bltu    t1, t2, .Lfsp_cpy
    sb      zero, 0(t3)

    /* Get DOS CWD (fallback to "/" if unavailable) */
    addi    a0, sp, 256
    li      a1, PATH_BUF_SIZE
    li      a7, DOS_GET_CWD
    ecall
    bgez    a0, .Lfsp_res
    li      t0, '/'
    sb      t0, 256(sp)
    sb      zero, 257(sp)

.Lfsp_res:
    addi    a0, sp, 256             /* base_abs */
    mv      a1, sp                  /* rel_or_abs */
    mv      a2, s0                  /* dst */
    li      a3, PATH_BUF_SIZE
    call    path_resolve
    bltz    a0, .Lfsp_inv
    li      a0, FILE_OK
    j       .Lfsp_ret

.Lfsp_inv:
    li      a0, FILE_ERR_INVALID
.Lfsp_ret:
    lw      s0, 520(sp)
    lw      ra, 524(sp)
    addi    sp, sp, 528
    ret
.size _file_str_to_abs_path, . - _file_str_to_abs_path


/* ----------------------------------------------------------------------------
 * _file_walk_parent(a0 = abs_path, a1 = out_parent_dir, a2 = out_leaf_48)
 *   -> a0 = FILE_OK | <0
 *   If abs_path is "/", opens root in out_parent_dir and sets out_leaf_48[0]=0.
 * ---------------------------------------------------------------------------- */
.section .text._file_walk_parent, "ax", @progbits
.type   _file_walk_parent, @function
_file_walk_parent:
    addi    sp, sp, -48             /* 0..15: tmp_dir, 16..47: regs */
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)

    mv      s0, a0                  /* cursor */
    mv      s1, a1                  /* out_parent_dir */
    mv      s2, a2                  /* out_leaf_48 */

    la      a0, g_file_state_ptr
    lw      a0, 0(a0)
    addi    a0, a0, FSTATE_OFF_DISK
    mv      a1, s1
    call    oafs_file_open_root
    bltz    a0, .Lfwp_oafs_err

    /* Check for "/" */
    lbu     t0, 0(s0)
    li      t1, '/'
    bne     t0, t1, .Lfwp_loop
    lbu     t0, 1(s0)
    bnez    t0, .Lfwp_loop
    sb      zero, 0(s2)
    li      a0, FILE_OK
    j       .Lfwp_ret

.Lfwp_loop:
    mv      a0, s0
    mv      a1, s2
    li      a2, PATH_COMPONENT_BUF_SIZE
    call    path_next_component
    bltz    a0, .Lfwp_oafs_err
    beqz    a0, .Lfwp_done          /* final component is in s2 */
    mv      s0, a0                  /* next_cursor */

    /* Intermediate component: must exist and be a directory */
    mv      a0, s1
    mv      a1, sp                  /* tmp_dir */
    mv      a2, s2
    call    oafs_dir_open
    bltz    a0, .Lfwp_oafs_err
    andi    t0, a1, OAFS_FLAG_DIR
    beqz    t0, .Lfwp_not_dir

    /* Copy tmp_dir -> out_parent_dir */
    lw      t0,  0(sp); sw t0,  0(s1)
    lw      t0,  4(sp); sw t0,  4(s1)
    lw      t0,  8(sp); sw t0,  8(s1)
    lw      t0, 12(sp); sw t0, 12(s1)
    j       .Lfwp_loop

.Lfwp_done:
    li      a0, FILE_OK
    j       .Lfwp_ret

.Lfwp_not_dir:
    li      a0, FILE_ERR_NOT_DIR
    j       .Lfwp_ret

.Lfwp_oafs_err:
    call    _file_map_oafs_err
.Lfwp_ret:
    lw      s2, 32(sp)
    lw      s1, 36(sp)
    lw      s0, 40(sp)
    lw      ra, 44(sp)
    addi    sp, sp, 48
    ret
.size _file_walk_parent, . - _file_walk_parent


/* ----------------------------------------------------------------------------
 * _file_walk_target(a0 = abs_path, a1 = out_file) -> (a0 = FILE_OK | <0, a1 = is_dir)
 * ---------------------------------------------------------------------------- */
.section .text._file_walk_target, "ax", @progbits
.type   _file_walk_target, @function
_file_walk_target:
    addi    sp, sp, -96             /* 0..47: leaf, 48..63: tmp, 64..95: regs */
    sw      ra, 92(sp)
    sw      s0, 88(sp)

    mv      s0, a1                  /* out_file */
    mv      a2, sp                  /* leaf */
    call    _file_walk_parent
    bltz    a0, .Lfwt_err

    lbu     t0, 0(sp)
    beqz    t0, .Lfwt_root

    mv      a0, s0                  /* parent_dir */
    addi    a1, sp, 48              /* tmp_target */
    mv      a2, sp                  /* leaf */
    call    oafs_dir_open
    bltz    a0, .Lfwt_oafs_err

    lw      t0, 48(sp); sw t0,  0(s0)
    lw      t0, 52(sp); sw t0,  4(s0)
    lw      t0, 56(sp); sw t0,  8(s0)
    lw      t0, 60(sp); sw t0, 12(s0)
    andi    a1, a1, OAFS_FLAG_DIR
    snez    a1, a1
    li      a0, FILE_OK
    j       .Lfwt_ret

.Lfwt_root:
    li      a0, FILE_OK
    li      a1, 1
    j       .Lfwt_ret

.Lfwt_oafs_err:
    call    _file_map_oafs_err
.Lfwt_err:
    li      a1, 0
.Lfwt_ret:
    lw      s0, 88(sp)
    lw      ra, 92(sp)
    addi    sp, sp, 96
    ret
.size _file_walk_target, . - _file_walk_target


/* ============================================================================
 * Exported Builtins (20 functions)
 * ============================================================================ */

/* ----------------------------------------------------------------------------
 * err_str(code) -> str
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_err_str, "ax", @progbits
.global itty_bi_file_err_str
.type   itty_bi_file_err_str, @function
itty_bi_file_err_str:
    li      t0, 1
    bne     a3, t0, .Lfes_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Lfes_type
    srai    t1, t1, 1               /* raw code */

    neg     t2, t1                  /* idx = -code */
    li      t3, 14
    bgeu    t2, t3, .Lfes_unk
    la      t4, _fstr_err_tbl
    slli    t2, t2, 2
    add     t4, t4, t2
    lw      a1, 0(t4)
    la      t0, _imod_base
    add     a1, a1, t0
    j       .Lfes_len
.Lfes_unk:
    la      a1, _fstr_unknown
.Lfes_len:
    mv      t0, a1
.Lfes_scan:
    lbu     t1, 0(t0)
    beqz    t1, .Lfes_mk
    addi    t0, t0, 1
    j       .Lfes_scan
.Lfes_mk:
    sub     a2, t0, a1
    tail    _file_make_str
.Lfes_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lfes_type:
    li a0, 0; li a1, ITTY_ERR_TYPE; ret
.size itty_bi_file_err_str, . - itty_bi_file_err_str


/* ----------------------------------------------------------------------------
 * open(path) -> fd >= 0 | <0
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_open, "ax", @progbits
.global itty_bi_file_open
.type   itty_bi_file_open, @function
itty_bi_file_open:
    li      t0, 1
    bne     a3, t0, .Lfop_call
    addi    sp, sp, -304            /* 0..255: abs, 256..271: tmp_file, 272..303: regs */
    sw      ra, 300(sp)
    sw      s0, 296(sp)

    lw      s0, 0(a2)               /* path_str */
    mv      a0, s0
    call    _file_is_str
    beqz    a0, .Lfop_type

    call    _file_ensure_disk
    bltz    a0, .Lfop_ret_err

    mv      a0, s0
    mv      a1, sp
    call    _file_str_to_abs_path
    bltz    a0, .Lfop_ret_err

    mv      a0, sp
    addi    a1, sp, 256
    call    _file_walk_target
    bltz    a0, .Lfop_ret_err
    bnez    a1, .Lfop_is_dir

    call    _file_alloc_slot        /* a0 = idx, a1 = slot_ptr */
    bltz    a0, .Lfop_too_many

    lw      t0, 256(sp); sw t0,  0(a1)
    lw      t0, 260(sp); sw t0,  4(a1)
    lw      t0, 264(sp); sw t0,  8(a1)
    lw      t0, 268(sp); sw t0, 12(a1)
    li      t0, 1
    sw      t0, FSLOT_OFF_ACTIVE(a1)
    lw      t1, FSLOT_OFF_GEN(a1)
    slli    t1, t1, 4
    or      a0, t1, a0              /* fd = (gen << 4) | idx */
    slli    a0, a0, 1               /* tagged fixnum */
    li      a1, ITTY_ERR_OK
    j       .Lfop_ret

.Lfop_is_dir:
    li      a0, FILE_ERR_IS_DIR
    j       .Lfop_ret_err
.Lfop_too_many:
    li      a0, FILE_ERR_TOO_MANY
.Lfop_ret_err:
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lfop_ret
.Lfop_type:
    li      a0, 0
    li      a1, ITTY_ERR_TYPE
.Lfop_ret:
    lw      s0, 296(sp)
    lw      ra, 300(sp)
    addi    sp, sp, 304
    ret
.Lfop_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_file_open, . - itty_bi_file_open


/* ----------------------------------------------------------------------------
 * create(path) -> fd >= 0 | <0 (exclusive)
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_create, "ax", @progbits
.global itty_bi_file_create
.type   itty_bi_file_create, @function
itty_bi_file_create:
    li      t0, 1
    bne     a3, t0, .Lfcr_call
    addi    sp, sp, -352            /* 0..255: abs, 256..303: leaf, 304..319: pdir, 320..351: regs */
    sw      ra, 348(sp)
    sw      s0, 344(sp)
    sw      s1, 340(sp)
    sw      s2, 336(sp)

    lw      s0, 0(a2)
    mv      a0, s0
    call    _file_is_str
    beqz    a0, .Lfcr_type

    call    _file_ensure_disk
    bltz    a0, .Lfcr_ret_err

    mv      a0, s0
    mv      a1, sp
    call    _file_str_to_abs_path
    bltz    a0, .Lfcr_ret_err

    mv      a0, sp
    addi    a1, sp, 304             /* parent_dir */
    addi    a2, sp, 256             /* leaf */
    call    _file_walk_parent
    bltz    a0, .Lfcr_ret_err

    lbu     t0, 256(sp)
    beqz    t0, .Lfcr_exists        /* "/" already exists */

    call    _file_alloc_slot        /* a0 = idx, a1 = slot_ptr */
    bltz    a0, .Lfcr_too_many
    mv      s1, a0                  /* idx */
    mv      s2, a1                  /* slot_ptr */

    addi    a0, sp, 304             /* parent_dir */
    mv      a1, s2                  /* out_file directly in slot */
    addi    a2, sp, 256             /* leaf */
    li      a3, 0                   /* regular file */
    li      a4, OAFS_TYPE_NONE
    call    oafs_dir_create
    bltz    a0, .Lfcr_oafs_err

    li      t0, 1
    sw      t0, FSLOT_OFF_ACTIVE(s2)
    lw      t1, FSLOT_OFF_GEN(s2)
    slli    t1, t1, 4
    or      a0, t1, s1
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lfcr_ret

.Lfcr_exists:
    li      a0, FILE_ERR_EXISTS
    j       .Lfcr_ret_err
.Lfcr_too_many:
    li      a0, FILE_ERR_TOO_MANY
    j       .Lfcr_ret_err
.Lfcr_oafs_err:
    call    _file_map_oafs_err
.Lfcr_ret_err:
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lfcr_ret
.Lfcr_type:
    li      a0, 0
    li      a1, ITTY_ERR_TYPE
.Lfcr_ret:
    lw      s2, 336(sp)
    lw      s1, 340(sp)
    lw      s0, 344(sp)
    lw      ra, 348(sp)
    addi    sp, sp, 352
    ret
.Lfcr_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_file_create, . - itty_bi_file_create


/* ----------------------------------------------------------------------------
 * close(fd) -> OK | ERR_BAD_FD
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_close, "ax", @progbits
.global itty_bi_file_close
.type   itty_bi_file_close, @function
itty_bi_file_close:
    li      t0, 1
    bne     a3, t0, .Lfcl_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Lfcl_type
    srai    a0, t1, 1

    addi    sp, sp, -16
    sw      ra, 12(sp)
    call    _file_lookup_fd
    beqz    a0, .Lfcl_bad

    sw      zero, FSLOT_OFF_ACTIVE(a0)
    lw      t0, FSLOT_OFF_GEN(a0)
    addi    t0, t0, 1
    li      t1, FILE_GEN_MASK
    and     t0, t0, t1
    bnez    t0, 1f
    li      t0, 1
1:
    sw      t0, FSLOT_OFF_GEN(a0)
    li      a0, (FILE_OK << 1)
    li      a1, ITTY_ERR_OK
    j       .Lfcl_ret
.Lfcl_bad:
    li      a0, (FILE_ERR_BAD_FD << 1)
    li      a1, ITTY_ERR_OK
.Lfcl_ret:
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Lfcl_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lfcl_type:
    li a0, 0; li a1, ITTY_ERR_TYPE; ret
.size itty_bi_file_close, . - itty_bi_file_close


/* ----------------------------------------------------------------------------
 * read_into(fd, buf, max_len) -> n >= 0 | <0
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_read_into, "ax", @progbits
.global itty_bi_file_read_into
.type   itty_bi_file_read_into, @function
itty_bi_file_read_into:
    li      t0, 3
    bne     a3, t0, .Lfri_call
    lw      t1, 0(a2)               /* fd */
    lw      t2, 8(a2)               /* max_len */
    or      t3, t1, t2
    andi    t3, t3, 1
    bnez    t3, .Lfri_type

    addi    sp, sp, -48
    sw      ra, 44(sp)
    sw      s0, 40(sp)
    sw      s1, 36(sp)
    sw      s2, 32(sp)
    sw      s3, 28(sp)
    sw      s4, 24(sp)

    mv      s0, a0                  /* vm */
    srai    s1, t1, 1               /* raw fd */
    lw      s2, 4(a2)               /* buf Str */
    srai    s3, t2, 1               /* raw max_len */

    mv      a0, s2
    call    _file_is_str
    beqz    a0, .Lfri_type_sp
    bltz    s3, .Lfri_domain_sp

    call    _file_ensure_disk
    bltz    a0, .Lfri_ret_err

    mv      a0, s1
    call    _file_lookup_fd
    beqz    a0, .Lfri_bad_fd
    mv      s4, a0                  /* slot_ptr */

    /* Clamp to_read = min(max_len, file_size - cursor) so huge max_len won't OOM */
    mv      a0, s4
    call    oafs_file_stat
    bltz    a0, .Lfri_oafs_err
    mv      s1, a1                  /* file_size */
    mv      a0, s4
    call    oafs_file_tell          /* a1 = cursor */
    bgeu    a1, s1, .Lfri_eof
    sub     t0, s1, a1              /* remaining */
    bleu    s3, t0, 1f
    mv      s3, t0                  /* s3 = to_read */
1:
    beqz    s3, .Lfri_eof

    /* Reserve capacity on buf (may trigger GC and move s2!) */
    mv      a0, s0
    mv      a1, s2
    mv      a2, s3
    VM_API_CALL VM_API_OFF_STR_RESERVE
    bnez    a1, .Lfri_vm_err
    mv      s2, a0                  /* updated buf */

    lw      t0, ITTY_STR_OFF_BUF(s2)
    addi    a1, t0, ITTY_RAWBUF_OFF_DATA
    mv      a0, s4
    mv      a2, s3
    call    oafs_file_read
    bltz    a0, .Lfri_oafs_err

    slli    t0, a0, 1
    sw      t0, ITTY_STR_OFF_LEN(s2)
    mv      a0, t0
    li      a1, ITTY_ERR_OK
    j       .Lfri_ret

.Lfri_eof:
    sw      zero, ITTY_STR_OFF_LEN(s2)
    li      a0, 0
    li      a1, ITTY_ERR_OK
    j       .Lfri_ret

.Lfri_bad_fd:
    li      a0, FILE_ERR_BAD_FD
    j       .Lfri_ret_err
.Lfri_oafs_err:
    call    _file_map_oafs_err
.Lfri_ret_err:
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lfri_ret
.Lfri_type_sp:
    li      a0, 0; li a1, ITTY_ERR_TYPE; j .Lfri_ret
.Lfri_domain_sp:
    li      a0, 0; li a1, ITTY_ERR_DOMAIN; j .Lfri_ret
.Lfri_vm_err:
    li      a0, 0
.Lfri_ret:
    lw      s4, 24(sp)
    lw      s3, 28(sp)
    lw      s2, 32(sp)
    lw      s1, 36(sp)
    lw      s0, 40(sp)
    lw      ra, 44(sp)
    addi    sp, sp, 48
    ret
.Lfri_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lfri_type:
    li a0, 0; li a1, ITTY_ERR_TYPE; ret
.size itty_bi_file_read_into, . - itty_bi_file_read_into


/* ----------------------------------------------------------------------------
 * write(fd, buf) -> n >= 0 | <0
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_write, "ax", @progbits
.global itty_bi_file_write
.type   itty_bi_file_write, @function
itty_bi_file_write:
    li      t0, 2
    bne     a3, t0, .Lfwr_call
    lw      t1, 0(a2)               /* fd */
    andi    t2, t1, 1
    bnez    t2, .Lfwr_type

    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)

    srai    s0, t1, 1               /* raw fd */
    lw      s1, 4(a2)               /* buf Str */
    mv      a0, s1
    call    _file_is_str
    beqz    a0, .Lfwr_type_sp

    call    _file_ensure_disk
    bltz    a0, .Lfwr_ret_err

    mv      a0, s0
    call    _file_lookup_fd
    beqz    a0, .Lfwr_bad_fd
    mv      s2, a0                  /* slot_ptr */

    /* Dynamic aliasing check */
    lw      a0, FSLOT_OFF_HEAD_LBA(s2)
    mv      a1, s2
    call    _file_has_alias
    bnez    a0, .Lfwr_busy

    lw      a2, ITTY_STR_OFF_LEN(s1)
    srli    a2, a2, 1               /* len */
    mv      a1, sp                  /* safe dummy ptr when len == 0 */
    beqz    a2, 1f
    lw      t0, ITTY_STR_OFF_BUF(s1)
    addi    a1, t0, ITTY_RAWBUF_OFF_DATA
1:
    mv      a0, s2
    call    oafs_file_write
    bltz    a0, .Lfwr_oafs_err

    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lfwr_ret

.Lfwr_bad_fd:
    li      a0, FILE_ERR_BAD_FD
    j       .Lfwr_ret_err
.Lfwr_busy:
    li      a0, FILE_ERR_BUSY
    j       .Lfwr_ret_err
.Lfwr_oafs_err:
    call    _file_map_oafs_err
.Lfwr_ret_err:
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lfwr_ret
.Lfwr_type_sp:
    li      a0, 0; li a1, ITTY_ERR_TYPE
.Lfwr_ret:
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.Lfwr_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lfwr_type:
    li a0, 0; li a1, ITTY_ERR_TYPE; ret
.size itty_bi_file_write, . - itty_bi_file_write


/* ----------------------------------------------------------------------------
 * seek(fd, off, whence) -> pos >= 0 | <0
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_seek, "ax", @progbits
.global itty_bi_file_seek
.type   itty_bi_file_seek, @function
itty_bi_file_seek:
    li      t0, 3
    bne     a3, t0, .Lfsk_call
    lw      t1, 0(a2)
    lw      t2, 4(a2)
    lw      t3, 8(a2)
    or      t4, t1, t2
    or      t4, t4, t3
    andi    t4, t4, 1
    bnez    t4, .Lfsk_type

    srai    t1, t1, 1               /* fd */
    srai    t2, t2, 1               /* off */
    srai    t3, t3, 1               /* whence */
    li      t4, 3
    bgeu    t3, t4, .Lfsk_domain

    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    mv      s0, t1
    mv      s1, t2
    mv      s2, t3

    call    _file_ensure_disk
    bltz    a0, .Lfsk_ret_err

    mv      a0, s0
    call    _file_lookup_fd
    beqz    a0, .Lfsk_bad_fd

    mv      a1, s1
    mv      a2, s2
    call    oafs_file_seek
    beqz    a0, .Lfsk_ok
    li      t0, OAFS_ERR_CLAMPED
    beq     a0, t0, .Lfsk_ok
    call    _file_map_oafs_err
    j       .Lfsk_ret_err

.Lfsk_ok:
    slli    a0, a1, 1               /* new_cursor (fixnum) */
    li      a1, ITTY_ERR_OK
    j       .Lfsk_ret

.Lfsk_bad_fd:
    li      a0, FILE_ERR_BAD_FD
.Lfsk_ret_err:
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
.Lfsk_ret:
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.Lfsk_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lfsk_type:
    li a0, 0; li a1, ITTY_ERR_TYPE; ret
.Lfsk_domain:
    li a0, 0; li a1, ITTY_ERR_DOMAIN; ret
.size itty_bi_file_seek, . - itty_bi_file_seek


/* ----------------------------------------------------------------------------
 * tell(fd) -> pos >= 0 | <0
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_tell, "ax", @progbits
.global itty_bi_file_tell
.type   itty_bi_file_tell, @function
itty_bi_file_tell:
    li      t0, 1
    bne     a3, t0, .Lftl_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Lftl_type
    srai    a0, t1, 1

    addi    sp, sp, -16
    sw      ra, 12(sp)
    call    _file_lookup_fd
    beqz    a0, .Lftl_bad
    call    oafs_file_tell          /* a1 = cursor */
    slli    a0, a1, 1
    li      a1, ITTY_ERR_OK
    j       .Lftl_ret
.Lftl_bad:
    li      a0, (FILE_ERR_BAD_FD << 1)
    li      a1, ITTY_ERR_OK
.Lftl_ret:
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Lftl_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lftl_type:
    li a0, 0; li a1, ITTY_ERR_TYPE; ret
.size itty_bi_file_tell, . - itty_bi_file_tell


/* ----------------------------------------------------------------------------
 * truncate(fd) -> OK | <0
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_truncate, "ax", @progbits
.global itty_bi_file_truncate
.type   itty_bi_file_truncate, @function
itty_bi_file_truncate:
    li      t0, 1
    bne     a3, t0, .Lftr_call
    lw      t1, 0(a2)
    andi    t2, t1, 1
    bnez    t2, .Lftr_type

    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    srai    s0, t1, 1

    call    _file_ensure_disk
    bltz    a0, .Lftr_ret_err

    mv      a0, s0
    call    _file_lookup_fd
    beqz    a0, .Lftr_bad_fd
    mv      s0, a0                  /* slot_ptr */

    lw      a0, FSLOT_OFF_HEAD_LBA(s0)
    mv      a1, s0
    call    _file_has_alias
    bnez    a0, .Lftr_busy

    mv      a0, s0
    call    oafs_file_truncate
    call    _file_map_oafs_err
    j       .Lftr_ret_err

.Lftr_bad_fd:
    li      a0, FILE_ERR_BAD_FD
    j       .Lftr_ret_err
.Lftr_busy:
    li      a0, FILE_ERR_BUSY
.Lftr_ret_err:
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.Lftr_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.Lftr_type:
    li a0, 0; li a1, ITTY_ERR_TYPE; ret
.size itty_bi_file_truncate, . - itty_bi_file_truncate


/* ----------------------------------------------------------------------------
 * read_all(path) -> str | <0
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_read_all, "ax", @progbits
.global itty_bi_file_read_all
.type   itty_bi_file_read_all, @function
itty_bi_file_read_all:
    li      t0, 1
    bne     a3, t0, .Lfra_call
    addi    sp, sp, -304            /* 0..255: abs, 256..271: f, 272..303: regs */
    sw      ra, 300(sp)
    sw      s0, 296(sp)
    sw      s1, 292(sp)
    sw      s2, 288(sp)

    mv      s0, a0                  /* vm */
    lw      s1, 0(a2)               /* path */
    mv      a0, s1
    call    _file_is_str
    beqz    a0, .Lfra_type

    call    _file_ensure_disk
    bltz    a0, .Lfra_ret_err

    mv      a0, s1
    mv      a1, sp
    call    _file_str_to_abs_path
    bltz    a0, .Lfra_ret_err

    mv      a0, sp
    addi    a1, sp, 256
    call    _file_walk_target
    bltz    a0, .Lfra_ret_err
    bnez    a1, .Lfra_is_dir

    addi    a0, sp, 256
    call    oafs_file_stat
    bltz    a0, .Lfra_oafs_err
    mv      s2, a1                  /* size_bytes */

    mv      a0, s0
    mv      a1, s2
    li      a2, 0
    VM_API_CALL VM_API_OFF_STR_NEW
    bnez    a1, .Lfra_vm_err
    mv      s1, a0                  /* new Str */
    beqz    s2, .Lfra_ok

    lw      t0, ITTY_STR_OFF_BUF(s1)
    addi    a1, t0, ITTY_RAWBUF_OFF_DATA
    addi    a0, sp, 256
    mv      a2, s2
    call    oafs_file_read
    bltz    a0, .Lfra_oafs_err

.Lfra_ok:
    mv      a0, s1
    li      a1, ITTY_ERR_OK
    j       .Lfra_ret

.Lfra_is_dir:
    li      a0, FILE_ERR_IS_DIR
    j       .Lfra_ret_err
.Lfra_oafs_err:
    call    _file_map_oafs_err
.Lfra_ret_err:
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lfra_ret
.Lfra_type:
    li      a0, 0; li a1, ITTY_ERR_TYPE; j .Lfra_ret
.Lfra_vm_err:
    li      a0, 0
.Lfra_ret:
    lw      s2, 288(sp)
    lw      s1, 292(sp)
    lw      s0, 296(sp)
    lw      ra, 300(sp)
    addi    sp, sp, 304
    ret
.Lfra_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_file_read_all, . - itty_bi_file_read_all


/* ----------------------------------------------------------------------------
 * read_all_into(path, buf) -> n >= 0 | <0
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_read_all_into, "ax", @progbits
.global itty_bi_file_read_all_into
.type   itty_bi_file_read_all_into, @function
itty_bi_file_read_all_into:
    li      t0, 2
    bne     a3, t0, .Lfrai_call
    addi    sp, sp, -304
    sw      ra, 300(sp)
    sw      s0, 296(sp)
    sw      s1, 292(sp)
    sw      s2, 288(sp)
    sw      s3, 284(sp)

    mv      s0, a0                  /* vm */
    lw      s1, 0(a2)               /* path */
    lw      s2, 4(a2)               /* buf */
    mv      a0, s1
    call    _file_is_str
    beqz    a0, .Lfrai_type
    mv      a0, s2
    call    _file_is_str
    beqz    a0, .Lfrai_type

    call    _file_ensure_disk
    bltz    a0, .Lfrai_ret_err

    mv      a0, s1
    mv      a1, sp
    call    _file_str_to_abs_path
    bltz    a0, .Lfrai_ret_err

    mv      a0, sp
    addi    a1, sp, 256
    call    _file_walk_target
    bltz    a0, .Lfrai_ret_err
    bnez    a1, .Lfrai_is_dir

    addi    a0, sp, 256
    call    oafs_file_stat
    bltz    a0, .Lfrai_oafs_err
    mv      s3, a1                  /* size_bytes */
    beqz    s3, .Lfrai_zero

    mv      a0, s0
    mv      a1, s2
    mv      a2, s3
    VM_API_CALL VM_API_OFF_STR_RESERVE
    bnez    a1, .Lfrai_vm_err
    mv      s2, a0

    lw      t0, ITTY_STR_OFF_BUF(s2)
    addi    a1, t0, ITTY_RAWBUF_OFF_DATA
    addi    a0, sp, 256
    mv      a2, s3
    call    oafs_file_read
    bltz    a0, .Lfrai_oafs_err

    slli    t0, a0, 1
    sw      t0, ITTY_STR_OFF_LEN(s2)
    mv      a0, t0
    li      a1, ITTY_ERR_OK
    j       .Lfrai_ret

.Lfrai_zero:
    sw      zero, ITTY_STR_OFF_LEN(s2)
    li      a0, 0
    li      a1, ITTY_ERR_OK
    j       .Lfrai_ret

.Lfrai_is_dir:
    li      a0, FILE_ERR_IS_DIR
    j       .Lfrai_ret_err
.Lfrai_oafs_err:
    call    _file_map_oafs_err
.Lfrai_ret_err:
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lfrai_ret
.Lfrai_type:
    li      a0, 0; li a1, ITTY_ERR_TYPE; j .Lfrai_ret
.Lfrai_vm_err:
    li      a0, 0
.Lfrai_ret:
    lw      s3, 284(sp)
    lw      s2, 288(sp)
    lw      s1, 292(sp)
    lw      s0, 296(sp)
    lw      ra, 300(sp)
    addi    sp, sp, 304
    ret
.Lfrai_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_file_read_all_into, . - itty_bi_file_read_all_into


/* ----------------------------------------------------------------------------
 * Shared: _file_write_or_append(a2 = args, a3 = argc, a4 = is_append)
 * ---------------------------------------------------------------------------- */
.section .text._file_write_or_append, "ax", @progbits
.type   _file_write_or_append, @function
_file_write_or_append:
    li      t0, 2
    bne     a3, t0, .Lfwa_call
    addi    sp, sp, -368            /* 0..255: abs, 256..303: leaf, 304..319: pdir, 320..335: f, 336..367: regs */
    sw      ra, 364(sp)
    sw      s0, 360(sp)
    sw      s1, 356(sp)
    sw      s2, 352(sp)

    lw      s0, 0(a2)               /* path */
    lw      s1, 4(a2)               /* buf */
    mv      s2, a4                  /* is_append */

    mv      a0, s0
    call    _file_is_str
    beqz    a0, .Lfwa_type
    mv      a0, s1
    call    _file_is_str
    beqz    a0, .Lfwa_type

    call    _file_ensure_disk
    bltz    a0, .Lfwa_ret_err

    mv      a0, s0
    mv      a1, sp
    call    _file_str_to_abs_path
    bltz    a0, .Lfwa_ret_err

    mv      a0, sp
    addi    a1, sp, 304             /* pdir */
    addi    a2, sp, 256             /* leaf */
    call    _file_walk_parent
    bltz    a0, .Lfwa_ret_err

    lbu     t0, 256(sp)
    beqz    t0, .Lfwa_is_dir

    addi    a0, sp, 304
    addi    a1, sp, 320             /* f */
    addi    a2, sp, 256
    call    oafs_dir_open
    bgez    a0, .Lfwa_existing
    li      t0, OAFS_ERR_NOT_FOUND
    bne     a0, t0, .Lfwa_oafs_err

    /* Create new file */
    addi    a0, sp, 304
    addi    a1, sp, 320
    addi    a2, sp, 256
    li      a3, 0
    li      a4, OAFS_TYPE_NONE
    call    oafs_dir_create
    bltz    a0, .Lfwa_oafs_err
    j       .Lfwa_do_write

.Lfwa_existing:
    andi    t0, a1, OAFS_FLAG_DIR
    bnez    t0, .Lfwa_is_dir
    lw      a0, 332(sp)             /* f.head_lba (320 + 12) */
    li      a1, 0
    call    _file_has_alias
    bnez    a0, .Lfwa_busy

    bnez    s2, .Lfwa_seek_end
    addi    a0, sp, 320
    call    oafs_file_truncate
    bltz    a0, .Lfwa_oafs_err
    j       .Lfwa_do_write

.Lfwa_seek_end:
    addi    a0, sp, 320
    li      a1, 0
    li      a2, OAFS_SEEK_END
    call    oafs_file_seek
    beqz    a0, .Lfwa_do_write
    li      t0, OAFS_ERR_CLAMPED
    bne     a0, t0, .Lfwa_oafs_err

.Lfwa_do_write:
    lw      a2, ITTY_STR_OFF_LEN(s1)
    srli    a2, a2, 1
    mv      a1, sp
    beqz    a2, 1f
    lw      t0, ITTY_STR_OFF_BUF(s1)
    addi    a1, t0, ITTY_RAWBUF_OFF_DATA
1:
    addi    a0, sp, 320
    call    oafs_file_write
    bltz    a0, .Lfwa_oafs_err
    li      a0, FILE_OK
    j       .Lfwa_ret_err

.Lfwa_is_dir:
    li      a0, FILE_ERR_IS_DIR
    j       .Lfwa_ret_err
.Lfwa_busy:
    li      a0, FILE_ERR_BUSY
    j       .Lfwa_ret_err
.Lfwa_oafs_err:
    call    _file_map_oafs_err
.Lfwa_ret_err:
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lfwa_ret
.Lfwa_type:
    li      a0, 0; li a1, ITTY_ERR_TYPE
.Lfwa_ret:
    lw      s2, 352(sp)
    lw      s1, 356(sp)
    lw      s0, 360(sp)
    lw      ra, 364(sp)
    addi    sp, sp, 368
    ret
.Lfwa_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size _file_write_or_append, . - _file_write_or_append

.section .text.itty_bi_file_write_all, "ax", @progbits
.global itty_bi_file_write_all
.type   itty_bi_file_write_all, @function
itty_bi_file_write_all:
    li      a4, 0
    tail    _file_write_or_append
.size itty_bi_file_write_all, . - itty_bi_file_write_all

.section .text.itty_bi_file_append_all, "ax", @progbits
.global itty_bi_file_append_all
.type   itty_bi_file_append_all, @function
itty_bi_file_append_all:
    li      a4, 1
    tail    _file_write_or_append
.size itty_bi_file_append_all, . - itty_bi_file_append_all


/* ----------------------------------------------------------------------------
 * stat(path) -> map { is_dir, size } | <0
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_stat, "ax", @progbits
.global itty_bi_file_stat
.type   itty_bi_file_stat, @function
itty_bi_file_stat:
    li      t0, 1
    bne     a3, t0, .Lfst_call
    addi    sp, sp, -304
    sw      ra, 300(sp)
    sw      s0, 296(sp)
    sw      s1, 292(sp)
    sw      s2, 288(sp)

    mv      s0, a0                  /* vm */
    lw      s1, 0(a2)               /* path */
    mv      a0, s1
    call    _file_is_str
    beqz    a0, .Lfst_type

    call    _file_ensure_disk
    bltz    a0, .Lfst_ret_err

    mv      a0, s1
    mv      a1, sp
    call    _file_str_to_abs_path
    bltz    a0, .Lfst_ret_err

    mv      a0, sp
    addi    a1, sp, 256
    call    _file_walk_target
    bltz    a0, .Lfst_ret_err
    mv      s1, a1                  /* is_dir (0 or 1) */
    li      s2, 0                   /* size = 0 for dirs */
    bnez    s1, .Lfst_mkmap

    addi    a0, sp, 256
    call    oafs_file_stat
    bltz    a0, .Lfst_oafs_err
    mv      s2, a1                  /* size_bytes */

.Lfst_mkmap:
    mv      a0, s0
    VM_API_CALL VM_API_OFF_MAP_NEW
    bnez    a1, .Lfst_vm_err

    mv      a1, a0                  /* map */
    mv      a0, s0
    la      a2, _fstr_is_dir_key
    li      a3, 6
    li      a4, ITTY_VAL_FALSE
    beqz    s1, 1f
    li      a4, ITTY_VAL_TRUE
1:
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lfst_vm_err

    mv      a1, a0                  /* map */
    mv      a0, s0
    la      a2, _fstr_size_key
    li      a3, 4
    slli    a4, s2, 1               /* size fixnum */
    VM_API_CALL VM_API_OFF_MAP_SET_RAW_STR
    bnez    a1, .Lfst_vm_err
    j       .Lfst_ret

.Lfst_oafs_err:
    call    _file_map_oafs_err
.Lfst_ret_err:
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lfst_ret
.Lfst_type:
    li      a0, 0; li a1, ITTY_ERR_TYPE; j .Lfst_ret
.Lfst_vm_err:
    li      a0, 0
.Lfst_ret:
    lw      s2, 288(sp)
    lw      s1, 292(sp)
    lw      s0, 296(sp)
    lw      ra, 300(sp)
    addi    sp, sp, 304
    ret
.Lfst_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_file_stat, . - itty_bi_file_stat


/* ----------------------------------------------------------------------------
 * listdir(path) -> vec<str> | <0
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_listdir, "ax", @progbits
.global itty_bi_file_listdir
.type   itty_bi_file_listdir, @function
itty_bi_file_listdir:
    li      t0, 1
    bne     a3, t0, .Lfld_call
    addi    sp, sp, -352            /* 0..255: abs, 256..271: dir, 272..319: name48, 320..351: regs */
    sw      ra, 348(sp)
    sw      s0, 344(sp)
    sw      s1, 340(sp)

    mv      s0, a0                  /* vm */
    lw      s1, 0(a2)               /* path */
    mv      a0, s1
    call    _file_is_str
    beqz    a0, .Lfld_type

    call    _file_ensure_disk
    bltz    a0, .Lfld_ret_err

    mv      a0, s1
    mv      a1, sp
    call    _file_str_to_abs_path
    bltz    a0, .Lfld_ret_err

    mv      a0, sp
    addi    a1, sp, 256
    call    _file_walk_target
    bltz    a0, .Lfld_ret_err
    beqz    a1, .Lfld_not_dir

    mv      a0, s0
    li      a1, 0
    VM_API_CALL VM_API_OFF_VEC_NEW
    bnez    a1, .Lfld_vm_err
    sw      a0, ITTY_GC_OFF_SCRATCH3(s0)    /* root vec across loop */

.Lfld_loop:
    addi    a0, sp, 256
    addi    a1, sp, 272
    call    oafs_dir_read
    beqz    a0, .Lfld_entry
    li      t0, OAFS_ERR_NOT_FOUND
    beq     a0, t0, .Lfld_done
    sw      zero, ITTY_GC_OFF_SCRATCH3(s0)
    call    _file_map_oafs_err
    j       .Lfld_ret_err

.Lfld_entry:
    /* Measure name_buf length */
    addi    t0, sp, 272
    mv      t1, t0
.Lfld_len:
    lbu     t2, 0(t1)
    beqz    t2, .Lfld_mkstr
    addi    t1, t1, 1
    j       .Lfld_len
.Lfld_mkstr:
    mv      a0, s0
    mv      a1, t0
    sub     a2, t1, t0
    call    _file_make_str
    bnez    a1, .Lfld_vm_err_clr

    mv      a2, a0                  /* name Str */
    mv      a0, s0
    lw      a1, ITTY_GC_OFF_SCRATCH3(s0)
    VM_API_CALL VM_API_OFF_VEC_PUSH
    bnez    a1, .Lfld_vm_err_clr
    sw      a0, ITTY_GC_OFF_SCRATCH3(s0)
    j       .Lfld_loop

.Lfld_done:
    lw      a0, ITTY_GC_OFF_SCRATCH3(s0)
    sw      zero, ITTY_GC_OFF_SCRATCH3(s0)
    li      a1, ITTY_ERR_OK
    j       .Lfld_ret

.Lfld_not_dir:
    li      a0, FILE_ERR_NOT_DIR
.Lfld_ret_err:
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lfld_ret
.Lfld_type:
    li      a0, 0; li a1, ITTY_ERR_TYPE; j .Lfld_ret
.Lfld_vm_err_clr:
    sw      zero, ITTY_GC_OFF_SCRATCH3(s0)
.Lfld_vm_err:
    li      a0, 0
.Lfld_ret:
    lw      s1, 340(sp)
    lw      s0, 344(sp)
    lw      ra, 348(sp)
    addi    sp, sp, 352
    ret
.Lfld_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_file_listdir, . - itty_bi_file_listdir


/* ----------------------------------------------------------------------------
 * mkdir(path) -> OK | <0
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_mkdir, "ax", @progbits
.global itty_bi_file_mkdir
.type   itty_bi_file_mkdir, @function
itty_bi_file_mkdir:
    li      t0, 1
    bne     a3, t0, .Lfmd_call
    addi    sp, sp, -336            /* 0..255: abs, 256..303: leaf, 304..319: pdir, 320..335: regs */
    sw      ra, 332(sp)
    sw      s0, 328(sp)

    lw      s0, 0(a2)
    mv      a0, s0
    call    _file_is_str
    beqz    a0, .Lfmd_type

    call    _file_ensure_disk
    bltz    a0, .Lfmd_ret_err

    mv      a0, s0
    mv      a1, sp
    call    _file_str_to_abs_path
    bltz    a0, .Lfmd_ret_err

    mv      a0, sp
    addi    a1, sp, 304
    addi    a2, sp, 256
    call    _file_walk_parent
    bltz    a0, .Lfmd_ret_err

    lbu     t0, 256(sp)
    beqz    t0, .Lfmd_exists

    addi    a0, sp, 304
    li      a1, 0                   /* out_file = NULL */
    addi    a2, sp, 256
    li      a3, OAFS_FLAG_DIR
    li      a4, OAFS_TYPE_NONE
    call    oafs_dir_create
    call    _file_map_oafs_err
    j       .Lfmd_ret_err

.Lfmd_exists:
    li      a0, FILE_ERR_EXISTS
.Lfmd_ret_err:
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lfmd_ret
.Lfmd_type:
    li      a0, 0; li a1, ITTY_ERR_TYPE
.Lfmd_ret:
    lw      s0, 328(sp)
    lw      ra, 332(sp)
    addi    sp, sp, 336
    ret
.Lfmd_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_file_mkdir, . - itty_bi_file_mkdir


/* ----------------------------------------------------------------------------
 * remove(path) -> OK | <0
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_remove, "ax", @progbits
.global itty_bi_file_remove
.type   itty_bi_file_remove, @function
itty_bi_file_remove:
    li      t0, 1
    bne     a3, t0, .Lfrm_call
    addi    sp, sp, -352            /* 0..255: abs, 256..303: leaf, 304..319: pdir, 320..335: tmp, 336..351: regs */
    sw      ra, 348(sp)
    sw      s0, 344(sp)

    lw      s0, 0(a2)
    mv      a0, s0
    call    _file_is_str
    beqz    a0, .Lfrm_type

    call    _file_ensure_disk
    bltz    a0, .Lfrm_ret_err

    mv      a0, s0
    mv      a1, sp
    call    _file_str_to_abs_path
    bltz    a0, .Lfrm_ret_err

    mv      a0, sp
    addi    a1, sp, 304
    addi    a2, sp, 256
    call    _file_walk_parent
    bltz    a0, .Lfrm_ret_err

    lbu     t0, 256(sp)
    beqz    t0, .Lfrm_inv           /* cannot remove "/" */

    /* Check if regular file is currently open */
    addi    a0, sp, 304
    addi    a1, sp, 320
    addi    a2, sp, 256
    call    oafs_dir_open
    bltz    a0, .Lfrm_oafs_err
    andi    t0, a1, OAFS_FLAG_DIR
    bnez    t0, .Lfrm_del
    lw      a0, 332(sp)             /* tmp.head_lba */
    li      a1, 0
    call    _file_has_alias
    bnez    a0, .Lfrm_busy

.Lfrm_del:
    addi    a0, sp, 304
    addi    a1, sp, 256
    call    oafs_dir_delete
.Lfrm_oafs_err:
    call    _file_map_oafs_err
    j       .Lfrm_ret_err

.Lfrm_inv:
    li      a0, FILE_ERR_INVALID
    j       .Lfrm_ret_err
.Lfrm_busy:
    li      a0, FILE_ERR_BUSY
.Lfrm_ret_err:
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lfrm_ret
.Lfrm_type:
    li      a0, 0; li a1, ITTY_ERR_TYPE
.Lfrm_ret:
    lw      s0, 344(sp)
    lw      ra, 348(sp)
    addi    sp, sp, 352
    ret
.Lfrm_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_file_remove, . - itty_bi_file_remove


/* ----------------------------------------------------------------------------
 * move(old, new) -> OK | <0
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_move, "ax", @progbits
.global itty_bi_file_move
.type   itty_bi_file_move, @function
itty_bi_file_move:
    li      t0, 2
    bne     a3, t0, .Lfmv_call
    /* Stack layout (688 B):
     *   0..255:   abs_old
     *   256..511: abs_new
     *   512..559: old_leaf (48 B)
     *   560..607: new_leaf (48 B)
     *   608..623: src_dir  (16 B)
     *   624..639: dst_dir  (16 B)
     *   640..655: tmp_file (16 B)
     *   656..687: saved regs
     */
    addi    sp, sp, -688
    sw      ra, 684(sp)
    sw      s0, 680(sp)
    sw      s1, 676(sp)

    lw      s0, 0(a2)               /* old */
    lw      s1, 4(a2)               /* new */
    mv      a0, s0
    call    _file_is_str
    beqz    a0, .Lfmv_type
    mv      a0, s1
    call    _file_is_str
    beqz    a0, .Lfmv_type

    call    _file_ensure_disk
    bltz    a0, .Lfmv_ret_err

    mv      a0, s0
    mv      a1, sp
    call    _file_str_to_abs_path
    bltz    a0, .Lfmv_ret_err

    mv      a0, s1
    addi    a1, sp, 256
    call    _file_str_to_abs_path
    bltz    a0, .Lfmv_ret_err

    /* Same canonical path: verify it exists, then no-op OK */
    mv      a0, sp
    addi    a1, sp, 256
    call    str_eq
    beqz    a0, .Lfmv_diff
    mv      a0, sp
    addi    a1, sp, 640
    call    _file_walk_target
    j       .Lfmv_ret_err

.Lfmv_diff:
    mv      a0, sp
    addi    a1, sp, 608             /* src_dir */
    addi    a2, sp, 512             /* old_leaf */
    call    _file_walk_parent
    bltz    a0, .Lfmv_ret_err
    lbu     t0, 512(sp)
    beqz    t0, .Lfmv_inv

    addi    a0, sp, 256
    addi    a1, sp, 624             /* dst_dir */
    addi    a2, sp, 560             /* new_leaf */
    call    _file_walk_parent
    bltz    a0, .Lfmv_ret_err
    lbu     t0, 560(sp)
    beqz    t0, .Lfmv_inv

    /* Verify source exists & check busy if regular file */
    addi    a0, sp, 608
    addi    a1, sp, 640
    addi    a2, sp, 512
    call    oafs_dir_open
    bltz    a0, .Lfmv_oafs_err
    andi    t0, a1, OAFS_FLAG_DIR
    bnez    t0, .Lfmv_do
    lw      a0, 652(sp)             /* tmp_file.head_lba (640 + 12) */
    li      a1, 0
    call    _file_has_alias
    bnez    a0, .Lfmv_busy

.Lfmv_do:
    addi    a0, sp, 608
    addi    a1, sp, 512
    addi    a2, sp, 624
    addi    a3, sp, 560
    call    oafs_dir_move
.Lfmv_oafs_err:
    call    _file_map_oafs_err
    j       .Lfmv_ret_err

.Lfmv_inv:
    li      a0, FILE_ERR_INVALID
    j       .Lfmv_ret_err
.Lfmv_busy:
    li      a0, FILE_ERR_BUSY
.Lfmv_ret_err:
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lfmv_ret
.Lfmv_type:
    li      a0, 0; li a1, ITTY_ERR_TYPE
.Lfmv_ret:
    lw      s1, 676(sp)
    lw      s0, 680(sp)
    lw      ra, 684(sp)
    addi    sp, sp, 688
    ret
.Lfmv_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_file_move, . - itty_bi_file_move


/* ----------------------------------------------------------------------------
 * getcwd() -> str | <0
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_getcwd, "ax", @progbits
.global itty_bi_file_getcwd
.type   itty_bi_file_getcwd, @function
itty_bi_file_getcwd:
    bnez    a3, .Lfgc_call
    addi    sp, sp, -272            /* 0..255: cwd, 256..271: regs */
    sw      ra, 268(sp)
    sw      s0, 264(sp)
    mv      s0, a0                  /* vm */

    mv      a0, sp
    li      a1, PATH_BUF_SIZE
    li      a7, DOS_GET_CWD
    ecall
    bltz    a0, .Lfgc_err

    mv      a2, a0                  /* len */
    mv      a0, s0
    mv      a1, sp
    call    _file_make_str
    j       .Lfgc_ret

.Lfgc_err:
    call    _file_map_oafs_err
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
.Lfgc_ret:
    lw      s0, 264(sp)
    lw      ra, 268(sp)
    addi    sp, sp, 272
    ret
.Lfgc_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_file_getcwd, . - itty_bi_file_getcwd


/* ----------------------------------------------------------------------------
 * chdir(path) -> OK | <0
 * ---------------------------------------------------------------------------- */
.section .text.itty_bi_file_chdir, "ax", @progbits
.global itty_bi_file_chdir
.type   itty_bi_file_chdir, @function
itty_bi_file_chdir:
    li      t0, 1
    bne     a3, t0, .Lfcd_call
    addi    sp, sp, -304            /* 0..255: abs, 256..271: tmp, 272..303: regs */
    sw      ra, 300(sp)
    sw      s0, 296(sp)

    lw      s0, 0(a2)
    mv      a0, s0
    call    _file_is_str
    beqz    a0, .Lfcd_type

    call    _file_ensure_disk
    bltz    a0, .Lfcd_ret_err

    mv      a0, s0
    mv      a1, sp
    call    _file_str_to_abs_path
    bltz    a0, .Lfcd_ret_err

    mv      a0, sp
    addi    a1, sp, 256
    call    _file_walk_target
    bltz    a0, .Lfcd_ret_err
    beqz    a1, .Lfcd_not_dir

    mv      a0, sp
    li      a7, DOS_SET_CWD
    ecall
    call    _file_map_oafs_err
    j       .Lfcd_ret_err

.Lfcd_not_dir:
    li      a0, FILE_ERR_NOT_DIR
.Lfcd_ret_err:
    slli    a0, a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lfcd_ret
.Lfcd_type:
    li      a0, 0; li a1, ITTY_ERR_TYPE
.Lfcd_ret:
    lw      s0, 296(sp)
    lw      ra, 300(sp)
    addi    sp, sp, 304
    ret
.Lfcd_call:
    li a0, 0; li a1, ITTY_ERR_CALL; ret
.size itty_bi_file_chdir, . - itty_bi_file_chdir
