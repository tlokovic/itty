/*
 * ============================================================================
 * Itty Runtime — Open-Addressed Hash Map (`itty_map.S`)
 * ============================================================================
 * Power-of-2 linear-probing hash table backed by a standard GC-traced `ValBuf`
 * of `2 * cap` words `[k0, v0, k1, v1, ...]`, with `ITTY_VAL_UNINIT` (0x05)
 * marking empty key slots and backward-shift deletion (zero tombstones).
 *
 * Keys must be 31-bit tagged ints or `Str` objects (`ITTY_ERR_TYPE` otherwise).
 * String keys are snapshotted as private `Str` copies on insert and copied
 * fresh on `itty_map_keys`.
 *
 * Exports:
 *   - itty_map_new(ctx) -> (map, err)
 *   - itty_map_get(map, key) -> (val, found_or_err: 1=found, 0=missing, >1=ERR_*)
 *   - itty_map_get_raw_str(map, ptr, len) -> (val, found: 1=found, 0=missing)
 *   - itty_map_set(ctx, map, key, val) -> (map, err)
 *   - itty_map_set_raw_str(ctx, map, ptr, len, val) -> (map, err)
 *   - itty_map_del(map, key) -> (removed_1_or_0, err)
 *   - itty_map_keys(ctx, map) -> (vec, err)
 * ============================================================================
 */

#include "itty_val.h"

.section .text.itty_map, "ax", @progbits

/* ----------------------------------------------------------------------------
 * _map_hash_bytes(a0 = ptr, a1 = len) -> (a0 = hash_u32, a1 = ITTY_ERR_OK)
 *   FNV-1a hash over raw byte slice. Leaf function; clobbers t0-t3.
 * ---------------------------------------------------------------------------- */
.type   _map_hash_bytes, @function
_map_hash_bytes:
    li      t0, 0x811C9DC5          /* FNV offset basis */
    li      t1, 0x01000193          /* FNV prime */
    beqz    a1, .Lmhb_done
    add     t2, a0, a1
.Lmhb_loop:
    lbu     t3, 0(a0)
    xor     t0, t0, t3
    mul     t0, t0, t1
    addi    a0, a0, 1
    bltu    a0, t2, .Lmhb_loop
.Lmhb_done:
    mv      a0, t0
    li      a1, ITTY_ERR_OK
    ret
.size _map_hash_bytes, . - _map_hash_bytes

/* ----------------------------------------------------------------------------
 * _map_hash_key(a0 = key) -> (a0 = hash_u32, a1 = ITTY_ERR_OK | ITTY_ERR_TYPE)
 * ---------------------------------------------------------------------------- */
.type   _map_hash_key, @function
_map_hash_key:
    andi    t0, a0, 1
    bnez    t0, .Lmhk_str
    /* Int key: multiplicative mix */
    li      t0, 0x9E3779B1
    mul     t0, a0, t0
    srli    t1, t0, 16
    xor     a0, t0, t1
    li      a1, ITTY_ERR_OK
    ret

.Lmhk_str:
    andi    t0, a0, ITTY_TAG_MASK
    li      t1, ITTY_TAG_OBJ
    bne     t0, t1, .Lmhk_bad
    lw      t0, ITTY_OBJ_OFF_HDR(a0)
    andi    t0, t0, ITTY_HDR_TYPE_MASK
    li      t1, ITTY_HDR_STR
    beq     t0, t1, .Lmhk_do_str
    li      t1, ITTY_HDR_VEC
    beq     t0, t1, .Lmhk_id
    li      t1, ITTY_HDR_MAP
    bne     t0, t1, .Lmhk_bad
.Lmhk_id:
    lw      a0, ITTY_VEC_OFF_ID(a0)
    li      t0, 0x9E3779B1
    mul     t0, a0, t0
    srli    t1, t0, 16
    xor     a0, t0, t1
    li      a1, ITTY_ERR_OK
    ret
.Lmhk_do_str:
    lw      a1, ITTY_STR_OFF_LEN(a0)
    srli    a1, a1, 1
    beqz    a1, .Lmhk_empty
    lw      a0, ITTY_STR_OFF_BUF(a0)
    addi    a0, a0, ITTY_RAWBUF_OFF_DATA
.Lmhk_empty:
    j       _map_hash_bytes

.Lmhk_bad:
    li      a0, 0
    li      a1, ITTY_ERR_TYPE
    ret
.size _map_hash_key, . - _map_hash_key


/* ----------------------------------------------------------------------------
 * _map_key_eq_raw_str(a0 = key_val, a1 = str_ptr, a2 = str_len) -> a0 = 1 or 0
 *   Compares a map key (int or Str) against a raw byte slice. Leaf function.
 * ---------------------------------------------------------------------------- */
.type   _map_key_eq_raw_str, @function
_map_key_eq_raw_str:
    andi    t0, a0, 1
    beqz    t0, .Lmker_no           /* int key != string */
    lw      t0, ITTY_OBJ_OFF_HDR(a0)
    andi    t0, t0, ITTY_HDR_TYPE_MASK
    li      t1, ITTY_HDR_STR
    bne     t0, t1, .Lmker_no       /* vec/map key != string */
    lw      t0, ITTY_STR_OFF_LEN(a0)
    slli    t1, a2, 1
    bne     t0, t1, .Lmker_no
    beqz    a2, .Lmker_yes
    lw      t1, ITTY_STR_OFF_BUF(a0)
    addi    t1, t1, ITTY_RAWBUF_OFF_DATA
    add     t2, t1, a2
.Lmker_cmp:
    bgeu    t1, t2, .Lmker_yes
    lbu     t3, 0(t1)
    lbu     t4, 0(a1)
    bne     t3, t4, .Lmker_no
    addi    t1, t1, 1
    addi    a1, a1, 1
    j       .Lmker_cmp
.Lmker_yes:
    li      a0, 1
    ret
.Lmker_no:
    li      a0, 0
    ret
.size _map_key_eq_raw_str, . - _map_key_eq_raw_str


/* ----------------------------------------------------------------------------
 * _map_key_eq(a0 = k1, a1 = k2) -> a0 = 1 if equal else 0
 *   Assumes k1 and k2 are valid keys (int or Str).
 * ---------------------------------------------------------------------------- */
.type   _map_key_eq, @function
_map_key_eq:
    beq     a0, a1, .Lmke_yes
    or      t0, a0, a1
    andi    t0, t0, 1
    beqz    t0, .Lmke_no            /* both ints and != */
    and     t0, a0, a1
    andi    t0, t0, 1
    beqz    t0, .Lmke_no            /* one int, one heap obj */
    lw      t0, ITTY_OBJ_OFF_HDR(a0)
    andi    t0, t0, ITTY_HDR_TYPE_MASK
    li      t1, ITTY_HDR_STR
    bne     t0, t1, .Lmke_no        /* k1 is vec/map and != k2 */
    lw      t0, ITTY_OBJ_OFF_HDR(a1)
    andi    t0, t0, ITTY_HDR_TYPE_MASK
    bne     t0, t1, .Lmke_no        /* k2 is vec/map and != k1 */

    /* Both Str: compare len then bytes */
    lw      t0, ITTY_STR_OFF_LEN(a0)
    lw      t1, ITTY_STR_OFF_LEN(a1)
    bne     t0, t1, .Lmke_no
    beqz    t0, .Lmke_yes
    srli    t0, t0, 1
    lw      t1, ITTY_STR_OFF_BUF(a0)
    lw      t2, ITTY_STR_OFF_BUF(a1)
    addi    t1, t1, ITTY_RAWBUF_OFF_DATA
    addi    t2, t2, ITTY_RAWBUF_OFF_DATA
    add     t3, t1, t0
.Lmke_cmp:
    bgeu    t1, t3, .Lmke_yes
    lbu     t4, 0(t1)
    lbu     t5, 0(t2)
    bne     t4, t5, .Lmke_no
    addi    t1, t1, 1
    addi    t2, t2, 1
    j       .Lmke_cmp
.Lmke_yes:
    li      a0, 1
    ret
.Lmke_no:
    li      a0, 0
    ret
.size _map_key_eq, . - _map_key_eq


/* ----------------------------------------------------------------------------
 * _map_clone_str(a0 = ctx, a1 = src_str) -> (a0 = new_str, a1 = err)
 *   Allocates a fresh copy of `src_str`. Note: caller must keep `src_str`
 *   rooted in a slot untouched by `itty_str_new` (which uses scratch0).
 *   Pass a2 = pointer to the GC root slot holding `src_str` so we can reload!
 * ---------------------------------------------------------------------------- */
.type   _map_clone_str, @function
_map_clone_str:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s0,  8(sp)
    mv      s0, a2                  /* &root_slot holding src_str */

    lw      t0, 0(s0)
    lw      a1, ITTY_STR_OFF_LEN(t0)
    srli    a1, a1, 1               /* len */
    li      a2, 0
    call    itty_str_new
    bnez    a1, .Lmcs_ret

    lw      t0, 0(s0)               /* reload fresh src_str */
    lw      t1, ITTY_STR_OFF_LEN(t0)
    srli    t1, t1, 1
    beqz    t1, .Lmcs_ok
    lw      t2, ITTY_STR_OFF_BUF(t0)
    lw      t3, ITTY_STR_OFF_BUF(a0)
    addi    t2, t2, ITTY_RAWBUF_OFF_DATA
    addi    t3, t3, ITTY_RAWBUF_OFF_DATA
    add     t4, t2, t1
.Lmcs_cpy:
    lbu     t5, 0(t2)
    sb      t5, 0(t3)
    addi    t2, t2, 1
    addi    t3, t3, 1
    bltu    t2, t4, .Lmcs_cpy
.Lmcs_ok:
    li      a1, ITTY_ERR_OK
.Lmcs_ret:
    lw      s0,  8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size _map_clone_str, . - _map_clone_str


/* ----------------------------------------------------------------------------
 * itty_map_new(a0 = ctx) -> (a0 = map_val, a1 = err)
 * ---------------------------------------------------------------------------- */
.global itty_map_new
.type   itty_map_new, @function
itty_map_new:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    li      a1, ITTY_HDR_MAP_2W
    li      a2, ITTY_MAP_SIZE
    call    itty_alloc_obj
    bnez    a1, .Lmn_ret
    li      t0, ITTY_VAL_EMPTY_BUF
    sw      t0, ITTY_MAP_OFF_BUF(a0)
    sw      zero, ITTY_MAP_OFF_LEN(a0)
    la      t0, _itty_next_obj_id
    lw      t1, 0(t0)
    addi    t2, t1, 1
    sw      t2, 0(t0)
    sw      t1, ITTY_MAP_OFF_ID(a0)
    li      a1, ITTY_ERR_OK
.Lmn_ret:
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
.size itty_map_new, . - itty_map_new


/* ----------------------------------------------------------------------------
 * itty_map_get(a0 = map_val, a1 = key)
 *   -> (a0 = val_if_found, a1 = 1 if found, 0 if missing, ITTY_ERR_TYPE on bad key)
 * ---------------------------------------------------------------------------- */
.global itty_map_get
.type   itty_map_get, @function
itty_map_get:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    sw      s4,  8(sp)

    mv      s0, a0                  /* map */
    mv      s1, a1                  /* key */

    mv      a0, s1
    call    _map_hash_key
    bnez    a1, .Lmg_bad_key

    lw      s2, ITTY_MAP_OFF_BUF(s0)
    li      t0, ITTY_VAL_EMPTY_BUF
    beq     s2, t0, .Lmg_miss

    lw      t0, ITTY_OBJ_OFF_HDR(s2)
    srli    t0, t0, (ITTY_HDR_CNT_SHIFT + 1)    /* cap = (2*cap)/2 */
    addi    s3, t0, -1                          /* mask = cap - 1 */
    and     s4, a0, s3                          /* slot = hash & mask */

.Lmg_probe:
    slli    t0, s4, 3               /* slot * 8 bytes */
    add     t1, s2, t0
    lw      a0, ITTY_VALBUF_OFF_DATA(t1)
    li      t2, ITTY_VAL_UNINIT
    beq     a0, t2, .Lmg_miss
    mv      a1, s1
    call    _map_key_eq
    bnez    a0, .Lmg_hit
    addi    s4, s4, 1
    and     s4, s4, s3
    j       .Lmg_probe

.Lmg_hit:
    slli    t0, s4, 3
    add     t1, s2, t0
    lw      a0, (ITTY_VALBUF_OFF_DATA + 4)(t1)
    li      a1, 1
    j       .Lmg_ret
.Lmg_miss:
    li      a0, 0
    li      a1, 0
    j       .Lmg_ret
.Lmg_bad_key:
    li      a0, 0
    li      a1, ITTY_ERR_TYPE
.Lmg_ret:
    lw      s4,  8(sp)
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size itty_map_get, . - itty_map_get


/* ----------------------------------------------------------------------------
 * _map_insert_raw(a0 = buf, a1 = mask, a2 = key, a3 = val)
 *   Inserts (key, val) into a ValBuf with guaranteed free slots (used on rehash).
 * ---------------------------------------------------------------------------- */
.type   _map_insert_raw, @function
_map_insert_raw:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    mv      s0, a0                  /* buf */
    mv      s1, a1                  /* mask */
    mv      s2, a2                  /* key */
    mv      s3, a3                  /* val */

    mv      a0, s2
    call    _map_hash_key
    and     t0, a0, s1              /* slot */
    li      t3, ITTY_VAL_UNINIT
.Lmir_probe:
    slli    t1, t0, 3
    add     t2, s0, t1
    lw      t4, ITTY_VALBUF_OFF_DATA(t2)
    beq     t4, t3, .Lmir_put
    addi    t0, t0, 1
    and     t0, t0, s1
    j       .Lmir_probe
.Lmir_put:
    sw      s2, ITTY_VALBUF_OFF_DATA(t2)
    sw      s3, (ITTY_VALBUF_OFF_DATA + 4)(t2)
    lw      s3, 12(sp); lw s2, 16(sp); lw s1, 20(sp); lw s0, 24(sp); lw ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _map_insert_raw, . - _map_insert_raw


/* ----------------------------------------------------------------------------
 * itty_map_get_raw_str(a0 = map_val, a1 = str_ptr, a2 = str_len)
 *   -> (a0 = val_if_found, a1 = 1 if found else 0)
 *   Zero-allocation lookup by raw byte slice (for OP_GET_FIELD).
 * ---------------------------------------------------------------------------- */
.global itty_map_get_raw_str
.type   itty_map_get_raw_str, @function
itty_map_get_raw_str:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    sw      s4,  8(sp)
    sw      s5,  4(sp)

    lw      s3, ITTY_MAP_OFF_BUF(a0)
    li      t0, ITTY_VAL_EMPTY_BUF
    beq     s3, t0, .Lmgr_miss

    mv      s1, a1                  /* str_ptr */
    mv      s2, a2                  /* str_len */
    mv      a0, s1
    mv      a1, s2
    call    _map_hash_bytes

    lw      t0, ITTY_OBJ_OFF_HDR(s3)
    srli    t0, t0, (ITTY_HDR_CNT_SHIFT + 1)    /* cap */
    addi    s4, t0, -1                          /* mask */
    and     s5, a0, s4                          /* slot */

.Lmgr_probe:
    slli    t0, s5, 3
    add     t1, s3, t0
    lw      a0, ITTY_VALBUF_OFF_DATA(t1)
    li      t2, ITTY_VAL_UNINIT
    beq     a0, t2, .Lmgr_miss
    mv      a1, s1
    mv      a2, s2
    call    _map_key_eq_raw_str
    bnez    a0, .Lmgr_hit
    addi    s5, s5, 1
    and     s5, s5, s4
    j       .Lmgr_probe

.Lmgr_hit:
    slli    t0, s5, 3
    add     t1, s3, t0
    lw      a0, (ITTY_VALBUF_OFF_DATA + 4)(t1)
    li      a1, 1
    j       .Lmgr_ret
.Lmgr_miss:
    li      a0, 0
    li      a1, 0
.Lmgr_ret:
    lw      s5,  4(sp)
    lw      s4,  8(sp)
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size itty_map_get_raw_str, . - itty_map_get_raw_str


/* ----------------------------------------------------------------------------
 * _map_insert_new_key(a0 = ctx) -> (a0 = updated map_val, a1 = err)
 *   Assumes SCRATCH1 = map, SCRATCH2 = private key, SCRATCH3 = val.
 *   Grows/rehashes if empty or load > 75%, inserts (key, val), bumps map->len.
 * ---------------------------------------------------------------------------- */
.type   _map_insert_new_key, @function
_map_insert_new_key:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    sw      s4,  8(sp)

    mv      s0, a0
    lw      t0, ITTY_GC_OFF_SCRATCH1(s0)
    lw      t1, ITTY_MAP_OFF_BUF(t0)
    li      t2, ITTY_VAL_EMPTY_BUF
    li      s2, ITTY_MAP_INIT_CAP
    beq     t1, t2, .Lmink_alloc_tbl

    /* Check load factor: grow if (len + 1) * 4 > cap * 3 */
    lw      t3, ITTY_OBJ_OFF_HDR(t1)
    srli    t4, t3, (ITTY_HDR_CNT_SHIFT + 1)    /* cap */
    lw      t5, ITTY_MAP_OFF_LEN(t0)
    srli    t5, t5, 1                           /* len */
    addi    t5, t5, 1
    slli    t5, t5, 2                           /* (len + 1) * 4 */
    slli    t6, t4, 1
    add     t6, t6, t4                          /* cap * 3 */
    bleu    t5, t6, .Lmink_do_insert

    srli    s2, t3, ITTY_HDR_CNT_SHIFT          /* new_cap = 2 * old_cap */
    li      t3, (ITTY_VALBUF_MAX_CAP >> 1)
    bgtu    s2, t3, .Lmink_oom

.Lmink_alloc_tbl:
    slli    t0, s2, 1                           /* word_count = 2 * new_cap */
    mv      a0, s0
    slli    a1, t0, ITTY_HDR_CNT_SHIFT
    ori     a1, a1, ITTY_HDR_VALBUF
    slli    a2, t0, 2
    addi    a2, a2, 11
    andi    a2, a2, -8
    call    itty_alloc_obj
    bnez    a1, .Lmink_fail_a1
    mv      s3, a0                              /* new_buf */

    /* Initialize all key slots of new_buf to ITTY_VAL_UNINIT */
    li      t0, 0
    li      t1, ITTY_VAL_UNINIT
.Lmink_init_nb:
    bgeu    t0, s2, .Lmink_rehash
    slli    t2, t0, 3
    add     t3, s3, t2
    sw      t1, ITTY_VALBUF_OFF_DATA(t3)
    addi    t0, t0, 1
    j       .Lmink_init_nb

.Lmink_rehash:
    lw      t0, ITTY_GC_OFF_SCRATCH1(s0)        /* reload map */
    lw      s4, ITTY_MAP_OFF_BUF(t0)            /* old_buf */
    sw      s3, ITTY_MAP_OFF_BUF(t0)            /* attach new_buf */
    li      t1, ITTY_VAL_EMPTY_BUF
    beq     s4, t1, .Lmink_do_insert

    lw      t2, ITTY_OBJ_OFF_HDR(s4)
    srli    t2, t2, (ITTY_HDR_CNT_SHIFT + 1)    /* old_cap */
    addi    sp, sp, -16
    sw      t2, 0(sp)                           /* old_cap */
    sw      zero, 4(sp)                         /* idx */
.Lmink_rh_loop:
    lw      t0, 4(sp)
    lw      t1, 0(sp)
    bgeu    t0, t1, .Lmink_rh_done
    slli    t2, t0, 3
    add     t3, s4, t2
    lw      a2, ITTY_VALBUF_OFF_DATA(t3)
    li      t4, ITTY_VAL_UNINIT
    beq     a2, t4, .Lmink_rh_next
    lw      a3, (ITTY_VALBUF_OFF_DATA + 4)(t3)
    mv      a0, s3                              /* new_buf */
    addi    a1, s2, -1                          /* new_mask */
    call    _map_insert_raw
.Lmink_rh_next:
    lw      t0, 4(sp)
    addi    t0, t0, 1
    sw      t0, 4(sp)
    j       .Lmink_rh_loop
.Lmink_rh_done:
    addi    sp, sp, 16

.Lmink_do_insert:
    lw      t0, ITTY_GC_OFF_SCRATCH1(s0)
    lw      a0, ITTY_MAP_OFF_BUF(t0)
    lw      t1, ITTY_OBJ_OFF_HDR(a0)
    srli    t1, t1, (ITTY_HDR_CNT_SHIFT + 1)
    addi    a1, t1, -1                          /* mask */
    lw      a2, ITTY_GC_OFF_SCRATCH2(s0)
    lw      a3, ITTY_GC_OFF_SCRATCH3(s0)
    call    _map_insert_raw

    lw      a0, ITTY_GC_OFF_SCRATCH1(s0)
    lw      t1, ITTY_MAP_OFF_LEN(a0)
    addi    t1, t1, 2                           /* len_fix += (1 << 1) */
    sw      t1, ITTY_MAP_OFF_LEN(a0)
    li      a1, ITTY_ERR_OK
    j       .Lmink_ret

.Lmink_oom:
    li      a1, ITTY_ERR_RESOURCE
.Lmink_fail_a1:
    li      a0, 0
.Lmink_ret:
    lw      s4,  8(sp)
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size _map_insert_new_key, . - _map_insert_new_key


/* ----------------------------------------------------------------------------
 * itty_map_set(a0 = ctx, a1 = map_val, a2 = key, a3 = val)
 *   -> (a0 = updated map_val, a1 = ITTY_ERR_OK | ERR_TYPE | ERR_RESOURCE)
 *   Roots map/key/val in scratch1/scratch2/scratch3 (scratch0 free for str_new).
 * ---------------------------------------------------------------------------- */
.global itty_map_set
.type   itty_map_set, @function
itty_map_set:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    sw      s4,  8(sp)

    mv      s0, a0                  /* ctx */
    sw      a1, ITTY_GC_OFF_SCRATCH1(s0)
    sw      a2, ITTY_GC_OFF_SCRATCH2(s0)
    sw      a3, ITTY_GC_OFF_SCRATCH3(s0)

    /* Validate key type & hash */
    mv      a0, a2
    call    _map_hash_key
    bnez    a1, .Lms_fail_a1
    mv      s1, a0                  /* hash */

    /* Check if key already exists -> overwrite in place (no growth/clone needed!) */
    lw      t0, ITTY_GC_OFF_SCRATCH1(s0)
    lw      s2, ITTY_MAP_OFF_BUF(t0)
    li      t1, ITTY_VAL_EMPTY_BUF
    beq     s2, t1, .Lms_new_key    /* empty map -> must insert */

    lw      t2, ITTY_OBJ_OFF_HDR(s2)
    srli    t2, t2, (ITTY_HDR_CNT_SHIFT + 1)    /* cap */
    addi    s3, t2, -1                          /* mask */
    and     s4, s1, s3                          /* slot */
.Lms_find:
    slli    t0, s4, 3
    add     t1, s2, t0
    lw      a0, ITTY_VALBUF_OFF_DATA(t1)
    li      t2, ITTY_VAL_UNINIT
    beq     a0, t2, .Lms_new_key
    lw      a1, ITTY_GC_OFF_SCRATCH2(s0)
    call    _map_key_eq
    bnez    a0, .Lms_overwrite
    addi    s4, s4, 1
    and     s4, s4, s3
    j       .Lms_find

.Lms_overwrite:
    slli    t0, s4, 3
    add     t1, s2, t0
    lw      t2, ITTY_GC_OFF_SCRATCH3(s0)
    sw      t2, (ITTY_VALBUF_OFF_DATA + 4)(t1)
    lw      a0, ITTY_GC_OFF_SCRATCH1(s0)
    li      a1, ITTY_ERR_OK
    j       .Lms_clear_ret

.Lms_new_key:
    /* If key is a Str, snapshot a private copy so mutating user Str can't corrupt map */
    lw      t0, ITTY_GC_OFF_SCRATCH2(s0)
    andi    t1, t0, 1
    beqz    t1, .Lms_call_ins
    lw      t1, ITTY_OBJ_OFF_HDR(t0)
    andi    t1, t1, ITTY_HDR_TYPE_MASK
    li      t2, ITTY_HDR_STR
    bne     t1, t2, .Lms_call_ins
    mv      a0, s0
    mv      a1, t0
    addi    a2, s0, ITTY_GC_OFF_SCRATCH2
    call    _map_clone_str
    bnez    a1, .Lms_fail_a1
    sw      a0, ITTY_GC_OFF_SCRATCH2(s0)

.Lms_call_ins:
    mv      a0, s0
    call    _map_insert_new_key
    j       .Lms_clear_ret

.Lms_fail_a1:
    li      a0, 0
.Lms_clear_ret:
    sw      zero, ITTY_GC_OFF_SCRATCH1(s0)
    sw      zero, ITTY_GC_OFF_SCRATCH2(s0)
    sw      zero, ITTY_GC_OFF_SCRATCH3(s0)
    lw      s4,  8(sp)
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size itty_map_set, . - itty_map_set


/* ----------------------------------------------------------------------------
 * itty_map_set_raw_str(a0 = ctx, a1 = map_val, a2 = str_ptr, a3 = str_len, a4 = val)
 *   -> (a0 = updated map_val, a1 = ITTY_ERR_OK | ERR_RESOURCE)
 *   Overwrites existing field with zero allocations; allocates a fresh Str key
 *   only when inserting a new field. `str_ptr` must not point into GC heap.
 * ---------------------------------------------------------------------------- */
.global itty_map_set_raw_str
.type   itty_map_set_raw_str, @function
itty_map_set_raw_str:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    sw      s4,  8(sp)
    sw      s5,  4(sp)

    mv      s0, a0                  /* ctx */
    mv      s1, a2                  /* str_ptr (immutable blob) */
    mv      s2, a3                  /* str_len */
    sw      a1, ITTY_GC_OFF_SCRATCH1(s0)
    sw      zero, ITTY_GC_OFF_SCRATCH2(s0)
    sw      a4, ITTY_GC_OFF_SCRATCH3(s0)

    lw      s3, ITTY_MAP_OFF_BUF(a1)
    li      t0, ITTY_VAL_EMPTY_BUF
    beq     s3, t0, .Lmsr_new_key

    mv      a0, s1
    mv      a1, s2
    call    _map_hash_bytes

    lw      t0, ITTY_OBJ_OFF_HDR(s3)
    srli    t0, t0, (ITTY_HDR_CNT_SHIFT + 1)    /* cap */
    addi    s4, t0, -1                          /* mask */
    and     s5, a0, s4                          /* slot */

.Lmsr_find:
    slli    t0, s5, 3
    add     t1, s3, t0
    lw      a0, ITTY_VALBUF_OFF_DATA(t1)
    li      t2, ITTY_VAL_UNINIT
    beq     a0, t2, .Lmsr_new_key
    mv      a1, s1
    mv      a2, s2
    call    _map_key_eq_raw_str
    bnez    a0, .Lmsr_overwrite
    addi    s5, s5, 1
    and     s5, s5, s4
    j       .Lmsr_find

.Lmsr_overwrite:
    slli    t0, s5, 3
    add     t1, s3, t0
    lw      t2, ITTY_GC_OFF_SCRATCH3(s0)
    sw      t2, (ITTY_VALBUF_OFF_DATA + 4)(t1)
    lw      a0, ITTY_GC_OFF_SCRATCH1(s0)
    li      a1, ITTY_ERR_OK
    j       .Lmsr_ret

.Lmsr_new_key:
    /* Allocate fresh Str key from (s1, s2) */
    mv      a0, s0
    mv      a1, s2
    li      a2, 0
    call    itty_str_new
    bnez    a1, .Lmsr_fail_a1
    sw      a0, ITTY_GC_OFF_SCRATCH2(s0)

    beqz    s2, .Lmsr_ins
    lw      t0, ITTY_STR_OFF_BUF(a0)
    addi    t0, t0, ITTY_RAWBUF_OFF_DATA
    mv      t1, s1
    add     t2, t1, s2
.Lmsr_cpy:
    lbu     t3, 0(t1)
    sb      t3, 0(t0)
    addi    t1, t1, 1
    addi    t0, t0, 1
    bltu    t1, t2, .Lmsr_cpy

.Lmsr_ins:
    mv      a0, s0
    call    _map_insert_new_key
    j       .Lmsr_ret

.Lmsr_fail_a1:
    li      a0, 0
.Lmsr_ret:
    sw      zero, ITTY_GC_OFF_SCRATCH1(s0)
    sw      zero, ITTY_GC_OFF_SCRATCH2(s0)
    sw      zero, ITTY_GC_OFF_SCRATCH3(s0)
    lw      s5,  4(sp)
    lw      s4,  8(sp)
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size itty_map_set_raw_str, . - itty_map_set_raw_str


/* ----------------------------------------------------------------------------
 * itty_map_del(a0 = map_val, a1 = key)
 *   -> (a0 = 1 if removed else 0 (raw), a1 = ITTY_ERR_OK | ERR_TYPE)
 *   Uses backward-shift deletion to keep probe chains unbroken (no tombstones).
 * ---------------------------------------------------------------------------- */
.global itty_map_del
.type   itty_map_del, @function
itty_map_del:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)
    sw      s3, 12(sp)
    sw      s4,  8(sp)
    sw      s5,  4(sp)

    mv      s0, a0                  /* map */
    mv      s1, a1                  /* key */

    mv      a0, s1
    call    _map_hash_key
    bnez    a1, .Lmd_bad_key

    lw      s2, ITTY_MAP_OFF_BUF(s0)
    li      t0, ITTY_VAL_EMPTY_BUF
    beq     s2, t0, .Lmd_miss

    lw      t0, ITTY_OBJ_OFF_HDR(s2)
    srli    t0, t0, (ITTY_HDR_CNT_SHIFT + 1)
    addi    s3, t0, -1              /* mask */
    and     s4, a0, s3              /* slot (becomes hole) */

.Lmd_find:
    slli    t0, s4, 3
    add     t1, s2, t0
    lw      a0, ITTY_VALBUF_OFF_DATA(t1)
    li      t2, ITTY_VAL_UNINIT
    beq     a0, t2, .Lmd_miss
    mv      a1, s1
    call    _map_key_eq
    bnez    a0, .Lmd_found
    addi    s4, s4, 1
    and     s4, s4, s3
    j       .Lmd_find

.Lmd_found:
    /* Decrement map->len */
    lw      t0, ITTY_MAP_OFF_LEN(s0)
    addi    t0, t0, -2
    sw      t0, ITTY_MAP_OFF_LEN(s0)

    /* Backward-shift loop: s4 = hole, s5 = cur */
    addi    s5, s4, 1
    and     s5, s5, s3
.Lmd_shift:
    slli    t0, s5, 3
    add     t1, s2, t0
    lw      a0, ITTY_VALBUF_OFF_DATA(t1)
    li      t2, ITTY_VAL_UNINIT
    beq     a0, t2, .Lmd_clear_hole

    /* Compute home = hash(k) & mask */
    call    _map_hash_key
    and     t0, a0, s3              /* home */
    sub     t1, s4, t0
    and     t1, t1, s3              /* dist(home, hole) */
    sub     t2, s5, t0
    and     t2, t2, s3              /* dist(home, cur) */
    bgeu    t1, t2, .Lmd_next_cur   /* don't move if dist(home, hole) >= dist(home, cur) */

    /* Move (k, v) from cur (s5) to hole (s4) */
    slli    t3, s5, 3; add t3, s2, t3
    slli    t4, s4, 3; add t4, s2, t4
    lw      t5, ITTY_VALBUF_OFF_DATA(t3)
    lw      t6, (ITTY_VALBUF_OFF_DATA + 4)(t3)
    sw      t5, ITTY_VALBUF_OFF_DATA(t4)
    sw      t6, (ITTY_VALBUF_OFF_DATA + 4)(t4)
    mv      s4, s5                  /* hole = cur */

.Lmd_next_cur:
    addi    s5, s5, 1
    and     s5, s5, s3
    j       .Lmd_shift

.Lmd_clear_hole:
    slli    t0, s4, 3
    add     t1, s2, t0
    li      t2, ITTY_VAL_UNINIT
    sw      t2, ITTY_VALBUF_OFF_DATA(t1)
    sw      zero, (ITTY_VALBUF_OFF_DATA + 4)(t1)
    li      a0, 1
    li      a1, ITTY_ERR_OK
    j       .Lmd_ret

.Lmd_miss:
    li      a0, 0
    li      a1, ITTY_ERR_OK
    j       .Lmd_ret
.Lmd_bad_key:
    li      a0, 0
    li      a1, ITTY_ERR_TYPE
.Lmd_ret:
    lw      s5,  4(sp)
    lw      s4,  8(sp)
    lw      s3, 12(sp)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size itty_map_del, . - itty_map_del


/* ----------------------------------------------------------------------------
 * itty_map_keys(a0 = ctx, a1 = map_val) -> (a0 = vec_val, a1 = err)
 *   Roots map in scratch2 and result Vec in scratch3 (scratch0/1 used by
 *   itty_str_new / itty_vec_push). Returns fresh Str copies for string keys.
 * ---------------------------------------------------------------------------- */
.global itty_map_keys
.type   itty_map_keys, @function
itty_map_keys:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s1, 20(sp)
    sw      s2, 16(sp)

    mv      s0, a0                  /* ctx */
    sw      a1, ITTY_GC_OFF_SCRATCH2(s0)

    lw      t0, ITTY_MAP_OFF_LEN(a1)
    srli    a1, t0, 1               /* init_cap = len */
    call    itty_vec_new
    bnez    a1, .Lmk_fail
    sw      a0, ITTY_GC_OFF_SCRATCH3(s0)

    lw      t0, ITTY_GC_OFF_SCRATCH2(s0)
    lw      t1, ITTY_MAP_OFF_BUF(t0)
    li      t2, ITTY_VAL_EMPTY_BUF
    beq     t1, t2, .Lmk_done

    lw      s2, ITTY_OBJ_OFF_HDR(t1)
    srli    s2, s2, (ITTY_HDR_CNT_SHIFT + 1)    /* cap */
    li      s1, 0                               /* idx */

.Lmk_loop:
    bgeu    s1, s2, .Lmk_done
    lw      t0, ITTY_GC_OFF_SCRATCH2(s0)
    lw      t1, ITTY_MAP_OFF_BUF(t0)
    slli    t2, s1, 3
    add     t3, t1, t2
    lw      a2, ITTY_VALBUF_OFF_DATA(t3)
    li      t4, ITTY_VAL_UNINIT
    beq     a2, t4, .Lmk_next

    /* If key is a Str, clone a fresh copy */
    andi    t4, a2, 1
    beqz    t4, .Lmk_push
    lw      t4, ITTY_OBJ_OFF_HDR(a2)
    andi    t4, t4, ITTY_HDR_TYPE_MASK
    li      t5, ITTY_HDR_STR
    bne     t4, t5, .Lmk_push
    /* Store key in scratch1 briefly? No, itty_str_new uses scratch0 only! */
    sw      a2, ITTY_GC_OFF_SCRATCH1(s0)
    mv      a0, s0
    mv      a1, a2
    addi    a2, s0, ITTY_GC_OFF_SCRATCH1
    call    _map_clone_str
    sw      zero, ITTY_GC_OFF_SCRATCH1(s0)
    bnez    a1, .Lmk_fail
    mv      a2, a0                  /* cloned Str */

.Lmk_push:
    mv      a0, s0
    lw      a1, ITTY_GC_OFF_SCRATCH3(s0)
    call    itty_vec_push
    bnez    a1, .Lmk_fail
    sw      a0, ITTY_GC_OFF_SCRATCH3(s0)

.Lmk_next:
    addi    s1, s1, 1
    j       .Lmk_loop

.Lmk_done:
    lw      a0, ITTY_GC_OFF_SCRATCH3(s0)
    li      a1, ITTY_ERR_OK
    j       .Lmk_ret
.Lmk_fail:
    li      a0, 0
.Lmk_ret:
    sw      zero, ITTY_GC_OFF_SCRATCH2(s0)
    sw      zero, ITTY_GC_OFF_SCRATCH3(s0)
    lw      s2, 16(sp)
    lw      s1, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret
.size itty_map_keys, . - itty_map_keys
