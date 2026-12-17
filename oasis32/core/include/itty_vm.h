/*
 * ============================================================================
 * Itty Virtual Machine — Runtime Context Layout (`itty_vm.h`)
 * ============================================================================
 * RULE: Pure #define integer/hex expressions and C-style comments only.
 * ============================================================================
 */

#ifndef ITTY_VM_H
#define ITTY_VM_H

#include "itty_val.h"
#include "itty_bc.h"
#include "itty_comp.h"

/* ----------------------------------------------------------------------------
 * VM Context (`VmCtx`, 448 bytes = 0x1C0, 16-byte aligned)
 * Note: `gc_ctx` is at offset 0x00 so `vm_ptr == gc_ctx_ptr`.
 * ---------------------------------------------------------------------------- */
#define VM_OFF_GC_CTX               0x00    /* 64 B: 0x00..0x3F */
#define VM_OFF_HOST_OPS             0x40
#define VM_OFF_HOST_CTX             0x44
#define VM_OFF_BLOB_BASE            0x48
#define VM_OFF_CODE_BASE            0x4C
#define VM_OFF_FNS_BASE             0x50
#define VM_OFF_CINTS_BASE           0x54
#define VM_OFF_CSTRS_BASE           0x58
#define VM_OFF_VSTACK_LIMIT         0x5C
#define VM_OFF_CSTACK_LIMIT         0x60
#define VM_OFF_YIELD_CNT            0x64
#define VM_OFF_EXIT_CODE            0x68
/* 0x6C..0x6F reserved for NATIVE_FIXED_POINT precision slots */
#define VM_OFF_JMPBUF               0x70    /* 56 B: ra, sp, s0..s11 (0x70..0xA7) */
#define VM_OFF_API_TABLE            0xA8    /* -> itty_vm_api_table (read-only) */
#define VM_OFF_MOD_TABLE            0xAC    /* -> VmModTable (or 0 if no .imods) */

/* Fixed GC root block (starts at 0xB0, up to 2 + 64 = 66 words) */
#define VM_OFF_ROOTS_BASE           0xB0
#define VM_OFF_CUR_ENV              0xB0    /* root[0] */
#define VM_OFF_ARGV_VEC             0xB4    /* root[1] */
#define VM_OFF_MOD_ENVS             0xB8    /* root[2..65] (64 modules max) */
#define VM_CTX_SIZE                 0x1C0   /* 448 B */

/* ----------------------------------------------------------------------------
 * VM Callback Table (`itty_vm_api_table`, pointed to by VM_OFF_API_TABLE)
 * Enables zero-relocation PIC `.imod` modules to call core VM/GC helpers.
 * ---------------------------------------------------------------------------- */
#define VM_API_OFF_STR_NEW          0x00    /* itty_str_new */
#define VM_API_OFF_STR_RESERVE      0x04    /* itty_str_reserve */
#define VM_API_OFF_VEC_NEW          0x08    /* itty_vec_new */
#define VM_API_OFF_VEC_PUSH         0x0C    /* itty_vec_push */
#define VM_API_OFF_VEC_CLEAR        0x10    /* itty_vec_clear */
#define VM_API_OFF_MAP_NEW          0x14    /* itty_map_new */
#define VM_API_OFF_MAP_SET_RAW_STR  0x18    /* itty_map_set_raw_str */
#define VM_API_OFF_GC_COLLECT       0x1C    /* itty_gc_collect */
#define VM_API_OFF_MOD_STATE        0x20    /* itty_vm_mod_state(vm, mod_id) */
#define VM_API_SIZE                 0x24    /* 36 B (9 function pointers) */

/* ----------------------------------------------------------------------------
 * Loaded `.imod` Module Table (`VmModTable`, pointed to by VM_OFF_MOD_TABLE)
 *   +0x00  max_mod_id (u32): highest indexed mod_id (entries 0..max_mod_id)
 *   +0x04  entries[max_mod_id + 1]: each 8 B { u32 base, u32 state }
 *     entry(mod_id) is at mod_table + 4 + mod_id * 8
 * ---------------------------------------------------------------------------- */
#define VM_MODTBL_OFF_MAX_ID        0x00
#define VM_MODTBL_OFF_ENTRIES       0x04
#define VM_MODTBL_ENTRY_OFF_BASE    0x00
#define VM_MODTBL_ENTRY_OFF_STATE   0x04
#define VM_MODTBL_ENTRY_SIZE        0x08

/* Stack sizes */
#define VM_VSTACK_BYTES_LARGE       8192    /* 2048 words */
#define VM_CSTACK_BYTES_LARGE       6144    /* 512 frames * 12 B */
#define VM_VSTACK_BYTES_SMALL       2048    /* 512 words (for small test arenas) */
#define VM_CSTACK_BYTES_SMALL       1536    /* 128 frames * 12 B */
#define VM_YIELD_INTERVAL           1024

#endif /* ITTY_VM_H */
