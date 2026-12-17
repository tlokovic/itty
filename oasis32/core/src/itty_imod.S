/*
 * ============================================================================
 * Itty Core — Bundled PIC `.imod` Scanner, Loader & Initializer (`itty_imod.S`)
 * ============================================================================
 * Pure RAM-testable core helpers (zero BIOS/DOS/OAFS dependencies):
 *   - itty_vm_imods_end(a0 = itbc_blob, a1 = limit) -> (a0 = mods_end, a1 = err)
 *   - itty_vm_load_imods(a0 = itbc_blob, a1 = ram_base, a2 = ram_end)
 *       -> (a0 = mod_table, a1 = new_ram_base, a2 = err)
 *   - itty_vm_init_imods(a0 = vm)
 * ============================================================================
 */

#include "itty_vm.h"

/* ----------------------------------------------------------------------------
 * itty_vm_imods_end(a0 = itbc_blob, a1 = limit) -> (a0 = mods_end, a1 = err)
 *   Pure leaf. Walks `itbc->num_ext_mods` consecutive `.imod` blobs starting
 *   at `align16(itbc_blob + itbc->total_size)` without exceeding `limit`.
 * ---------------------------------------------------------------------------- */
.section .text.itty_vm_imods_end, "ax", @progbits
.global itty_vm_imods_end
.type   itty_vm_imods_end, @function
itty_vm_imods_end:
    lw      t0, ITBC_HDR_OFF_MAGIC(a0)
    li      t1, ITBC_MAGIC
    bne     t0, t1, .Lime_err

    lw      t0, ITBC_HDR_OFF_TOTAL_SIZE(a0)
    addi    t0, t0, 15
    andi    t0, t0, -16
    add     t2, a0, t0                  /* t2 = first imod (itbc + align16(sz)) */
    bgtu    t2, a1, .Lime_err

    lw      t3, ITBC_HDR_OFF_NUM_EXT_MODS(a0)
    beqz    t3, .Lime_ok

    li      t4, IMOD_MAGIC
.Lime_loop:
    addi    t5, t2, IMOD_HDR_SIZE
    bgtu    t5, a1, .Lime_err
    lw      t5, IMOD_HDR_OFF_MAGIC(t2)
    bne     t5, t4, .Lime_err
    lw      t5, IMOD_HDR_OFF_TOTAL_SIZE(t2)
    li      t6, IMOD_HDR_SIZE
    bltu    t5, t6, .Lime_err
    andi    t6, t5, 15
    bnez    t6, .Lime_err
    sub     t6, a1, t2                  /* remaining bytes */
    bgtu    t5, t6, .Lime_err
    add     t2, t2, t5
    addi    t3, t3, -1
    bnez    t3, .Lime_loop

.Lime_ok:
    mv      a0, t2
    li      a1, ITTY_ERR_OK
    ret
.Lime_err:
    li      a0, 0
    li      a1, ITTY_ERR_LOAD
    ret
.size itty_vm_imods_end, . - itty_vm_imods_end


/* ----------------------------------------------------------------------------
 * itty_vm_load_imods(a0 = itbc_blob, a1 = ram_base, a2 = ram_end)
 *   -> (a0 = mod_table, a1 = new_ram_base, a2 = err)
 *   Validates all bundled `.imod` blobs after `itbc_blob`, carves `VmModTable`
 *   and zeroed per-module `state_size` regions from `[ram_base, ram_end)`, and
 *   verifies every `ext_mod_id` required by `itbc_blob` is present.
 * ---------------------------------------------------------------------------- */
.section .text.itty_vm_load_imods, "ax", @progbits
.global itty_vm_load_imods
.type   itty_vm_load_imods, @function
itty_vm_load_imods:
    lw      t0, ITBC_HDR_OFF_NUM_EXT_MODS(a0)
    bnez    t0, .Lmli_have
    /* Fast path: zero extension modules */
    li      a0, 0
    /* a1 = ram_base unchanged */
    li      a2, ITTY_ERR_OK
    ret

.Lmli_have:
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

    mv      s0, a0                      /* itbc_blob */
    mv      s1, a1                      /* ram_base */
    mv      s2, a2                      /* ram_end */
    mv      s3, t0                      /* num_ext_mods */

    /* First imod starts at itbc_blob + align16(itbc_total_size) */
    lw      t0, ITBC_HDR_OFF_TOTAL_SIZE(s0)
    addi    t0, t0, 15
    andi    t0, t0, -16
    add     s4, s0, t0                  /* s4 = imods_start */

    /* Pass 1: validate every .imod header and find max_mod_id */
    mv      t0, s4                      /* cursor */
    mv      t1, s3                      /* remaining */
    li      s5, 0                       /* s5 = max_mod_id */
    li      t6, IMOD_MAGIC
.Lmli_p1:
    lw      t2, IMOD_HDR_OFF_MAGIC(t0)
    bne     t2, t6, .Lmli_err_load

    lhu     t2, IMOD_HDR_OFF_MOD_ID(t0)
    beqz    t2, .Lmli_err_load
    li      t3, 255
    bgtu    t2, t3, .Lmli_err_load
    bleu    t2, s5, .Lmli_p1_max_ok
    mv      s5, t2
.Lmli_p1_max_ok:

    lhu     t2, IMOD_HDR_OFF_FN_COUNT(t0)
    beqz    t2, .Lmli_err_load
    li      t3, 256
    bgtu    t2, t3, .Lmli_err_load

    slli    t3, t2, 2
    addi    t3, t3, IMOD_HDR_SIZE       /* hdr_end = 20 + 4*fn_count */
    lw      t4, IMOD_HDR_OFF_TOTAL_SIZE(t0)
    bltu    t4, t3, .Lmli_err_load
    andi    t5, t4, 15
    bnez    t5, .Lmli_err_load

    /* Check init_off if non-zero */
    lw      t5, IMOD_HDR_OFF_INIT_OFF(t0)
    beqz    t5, .Lmli_p1_next
    bltu    t5, t3, .Lmli_err_load
    bgeu    t5, t4, .Lmli_err_load
    andi    t5, t5, 1
    bnez    t5, .Lmli_err_load

.Lmli_p1_next:
    add     t0, t0, t4
    addi    t1, t1, -1
    bnez    t1, .Lmli_p1

    /* Carve VmModTable at align16(ram_base) */
    addi    s6, s1, 15
    andi    s6, s6, -16                 /* s6 = mod_table */
    addi    t0, s5, 1                   /* max_mod_id + 1 */
    slli    t0, t0, 3                   /* * 8 */
    addi    t0, t0, VM_MODTBL_OFF_ENTRIES
    addi    t0, t0, 15
    andi    t0, t0, -16                 /* tbl_size (16B-aligned) */
    sub     t1, s2, s6
    bltu    t1, t0, .Lmli_err_res
    add     s7, s6, t0                  /* s7 = cur_arena */

    /* Zero VmModTable and store max_mod_id */
    mv      t1, s6
.Lmli_ztbl:
    sw      zero, 0(t1)
    addi    t1, t1, 4
    bltu    t1, s7, .Lmli_ztbl
    sw      s5, VM_MODTBL_OFF_MAX_ID(s6)

    /* Pass 2: populate entries and carve zeroed state_size blocks */
    mv      t0, s4                      /* cursor */
    mv      t1, s3                      /* remaining */
.Lmli_p2:
    lhu     t2, IMOD_HDR_OFF_MOD_ID(t0)
    slli    t3, t2, 3
    add     t3, s6, t3
    addi    t3, t3, VM_MODTBL_OFF_ENTRIES

    /* Reject duplicate mod_id */
    lw      t4, VM_MODTBL_ENTRY_OFF_BASE(t3)
    bnez    t4, .Lmli_err_load
    sw      t0, VM_MODTBL_ENTRY_OFF_BASE(t3)

    lw      t4, IMOD_HDR_OFF_STATE_SIZE(t0)
    beqz    t4, .Lmli_p2_next
    addi    t4, t4, 15
    andi    t4, t4, -16                 /* aligned state_size */
    sub     t5, s2, s7
    bltu    t5, t4, .Lmli_err_res
    sw      s7, VM_MODTBL_ENTRY_OFF_STATE(t3)
    add     t5, s7, t4
.Lmli_zst:
    sw      zero, 0(s7)
    addi    s7, s7, 4
    bltu    s7, t5, .Lmli_zst

.Lmli_p2_next:
    lw      t4, IMOD_HDR_OFF_TOTAL_SIZE(t0)
    add     t0, t0, t4
    addi    t1, t1, -1
    bnez    t1, .Lmli_p2

    /* Pass 3: verify every mod_id requested in ITBC ext_mods[] is loaded */
    lw      t0, ITBC_HDR_OFF_EXT_MODS_OFF(s0)
    beqz    t0, .Lmli_err_load
    add     t0, s0, t0                  /* req_ptr */
    add     t1, t0, s3                  /* req_end */
.Lmli_p3:
    lbu     t2, 0(t0)
    bgtu    t2, s5, .Lmli_err_load
    slli    t3, t2, 3
    add     t3, s6, t3
    lw      t4, (VM_MODTBL_OFF_ENTRIES + VM_MODTBL_ENTRY_OFF_BASE)(t3)
    beqz    t4, .Lmli_err_load
    addi    t0, t0, 1
    bltu    t0, t1, .Lmli_p3

    mv      a0, s6                      /* mod_table */
    mv      a1, s7                      /* new_ram_base */
    li      a2, ITTY_ERR_OK
    j       .Lmli_ret

.Lmli_err_load:
    li      a0, 0
    mv      a1, s1
    li      a2, ITTY_ERR_LOAD
    j       .Lmli_ret

.Lmli_err_res:
    li      a0, 0
    mv      a1, s1
    li      a2, ITTY_ERR_RESOURCE

.Lmli_ret:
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
.size itty_vm_load_imods, . - itty_vm_load_imods


/* ----------------------------------------------------------------------------
 * itty_vm_init_imods(a0 = vm)
 *   Calls `mod_base + init_off(a0 = vm, a1 = state_ptr)` for every loaded
 *   `.imod` whose `init_off != 0`.
 * ---------------------------------------------------------------------------- */
.section .text.itty_vm_init_imods, "ax", @progbits
.global itty_vm_init_imods
.type   itty_vm_init_imods, @function
itty_vm_init_imods:
    lw      t0, VM_OFF_MOD_TABLE(a0)
    beqz    t0, .Lmii_ret_leaf

    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)

    mv      s0, a0                      /* vm */
    mv      s1, t0                      /* mod_table */
    lw      s2, VM_MODTBL_OFF_MAX_ID(s1)
    li      s3, 1                       /* id = 1..max_mod_id */

.Lmii_loop:
    bgtu    s3, s2, .Lmii_done
    slli    t0, s3, 3
    add     t0, s1, t0
    lw      t1, (VM_MODTBL_OFF_ENTRIES + VM_MODTBL_ENTRY_OFF_BASE)(t0)
    beqz    t1, .Lmii_next
    lw      t2, IMOD_HDR_OFF_INIT_OFF(t1)
    beqz    t2, .Lmii_next
    add     t2, t1, t2                  /* target = base + init_off */
    mv      a0, s0
    lw      a1, (VM_MODTBL_OFF_ENTRIES + VM_MODTBL_ENTRY_OFF_STATE)(t0)
    jalr    ra, t2, 0
.Lmii_next:
    addi    s3, s3, 1
    j       .Lmii_loop

.Lmii_done:
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
.Lmii_ret_leaf:
    ret
.size itty_vm_init_imods, . - itty_vm_init_imods
