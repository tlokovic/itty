/*
 * ============================================================================
 * Itty Runtime — Value Representation, Heap Headers, GC Context & Errors
 * ============================================================================
 * RULE: Pure #define integer/hex expressions and C-style comments only
 *       (safe for direct #include in `.S` RISC-V assembly).
 *
 * Reference: oasis32/README.md §3–§4, README.md §Value Types
 * ============================================================================
 */

#ifndef ITTY_VAL_H
#define ITTY_VAL_H

/* ----------------------------------------------------------------------------
 * Language Error Codes (process exit codes 1..8; 0 = success)
 * ---------------------------------------------------------------------------- */
#define ITTY_ERR_OK                 0
#define ITTY_ERR_LOAD               1
#define ITTY_ERR_LEX                2
#define ITTY_ERR_SYNTAX             3
#define ITTY_ERR_NAME               4
#define ITTY_ERR_TYPE               5
#define ITTY_ERR_CALL               6
#define ITTY_ERR_DOMAIN             7
#define ITTY_ERR_RESOURCE           8
#define ITTY_ERR_FAIL               9

/* ----------------------------------------------------------------------------
 * 32-Bit Tagged Value Representation (8-byte aligned heap)
 *   bit 0 == 0  : 31-bit signed fixnum (val << 1, range [-2^30, 2^30 - 1])
 *   bits [2:0] == 011 (3) : Heap Object pointer (raw_ptr | 3)
 *   bits [2:0] == 101 (5) : Immediate (bit 7 = 0) or Heap Header (bit 7 = 1)
 *   bits [2:0] == 111 (7) : GC Forwarding pointer (new_raw_ptr | 7, GC-only)
 * ---------------------------------------------------------------------------- */
#define ITTY_TAG_MASK               7
#define ITTY_TAG_OBJ                3
#define ITTY_TAG_IMM                5
#define ITTY_TAG_FWD                7

/* Tagged 31-bit fixnum constants (raw << 1) */
#define ITTY_FIX_ZERO               0x00000000
#define ITTY_FIX_ONE                0x00000002
#define ITTY_FIX_NEG_ONE            0xFFFFFFFE  /* (-1) << 1 */
#define ITTY_FIX_MIN                0x80000000  /* (-1073741824) << 1 */
#define ITTY_FIX_MAX                0x7FFFFFFE  /* (+1073741823) << 1 */

/* Immediates (tag = 101, bit 7 = 0) */
#define ITTY_VAL_UNINIT             0x05        /* uninitialized var slot */
#define ITTY_VAL_EMPTY_BUF          0x0D        /* 0-cap Str/Vec buf & root env */
#define ITTY_VAL_BUILTIN_TAG        0x15        /* (id << 8) | 0x15 */
#define ITTY_EXT_MOD_SHIFT          8           /* id = (mod_id << 8) | fn_idx */
#define ITTY_EXT_FN_MASK            0xFF
#define ITTY_EXT_ID(mod_id, fn_idx) (((mod_id) << ITTY_EXT_MOD_SHIFT) | (fn_idx))
#define ITTY_VAL_FALSE              0x1D        /* boolean false */
#define ITTY_VAL_TRUE               0x25        /* boolean true */
#define ITTY_VAL_NULL               0x2D        /* null sentinel */
#define ITTY_IMM_TAG_MASK           0xFF

/* ----------------------------------------------------------------------------
 * Heap Object Header Layout (stored at word 0 of every heap object)
 *   [31:8]  count  (24-bit byte capacity for Raw, or word count for Traced)
 *   [7]     1      (header marker, disjoint from all immediates)
 *   [6]     P      (0 = raw bytes, 1 = traced tagged value words)
 *   [5:3]   sub    (3-bit subtype)
 *   [2:0]   101    (tag 5, never 111 forwarding)
 * ---------------------------------------------------------------------------- */
#define ITTY_HDR_CNT_SHIFT          8
#define ITTY_HDR_MARKER             0x85        /* bit 7 = 1, tag = 101 */
#define ITTY_HDR_TRACED             0x40        /* bit 6 = 1 (traced words) */
#define ITTY_HDR_TYPE_MASK          0xFF        /* low byte identifies class+sub */

/* Raw heap object header bases (P = 0) */
#define ITTY_HDR_RAWBUF             0x85        /* sub 0: raw byte buffer */

/* Traced heap object header bases (P = 1) */
#define ITTY_HDR_STR                0xC5        /* sub 0: Str { buf, len_fix } */
#define ITTY_HDR_VEC                0xCD        /* sub 1: Vec { buf, len_fix } */
#define ITTY_HDR_VALBUF             0xD5        /* sub 2: ValBuf { elem[...] } */
#define ITTY_HDR_CLOSURE            0xDD        /* sub 3: Closure { env, fn_id } */
#define ITTY_HDR_ENV                0xE5        /* sub 4: Env { parent, slot[...] } */
#define ITTY_HDR_MAP                0xED        /* sub 5: Map { buf, len_fix } */

/* Pre-built fixed-size headers */
#define ITTY_HDR_STR_2W             ((2 << ITTY_HDR_CNT_SHIFT) | ITTY_HDR_STR)
#define ITTY_HDR_VEC_2W             ((2 << ITTY_HDR_CNT_SHIFT) | ITTY_HDR_VEC)
#define ITTY_HDR_CLOSURE_2W         ((2 << ITTY_HDR_CNT_SHIFT) | ITTY_HDR_CLOSURE)
#define ITTY_HDR_MAP_2W             ((2 << ITTY_HDR_CNT_SHIFT) | ITTY_HDR_MAP)

/* ----------------------------------------------------------------------------
 * Tag-Cancelled Byte Offsets from Tagged Heap Pointer (`p = raw_ptr | 3`)
 *   raw_ptr + 0  =>  -3(p)   (header word)
 *   raw_ptr + 4  =>  +1(p)   (payload word 0 / raw byte 0)
 *   raw_ptr + 8  =>  +5(p)   (payload word 1)
 * ---------------------------------------------------------------------------- */
#define ITTY_OBJ_OFF_HDR            (-3)
#define ITTY_OBJ_OFF_W0             1
#define ITTY_OBJ_OFF_W1             5

#define ITTY_STR_OFF_BUF            1
#define ITTY_STR_OFF_LEN            5
#define ITTY_STR_SIZE               16

#define ITTY_VEC_OFF_BUF            1
#define ITTY_VEC_OFF_LEN            5
#define ITTY_VEC_OFF_ID             9       /* untraced 32-bit identity hash ID */
#define ITTY_VEC_SIZE               16

#define ITTY_MAP_OFF_BUF            1
#define ITTY_MAP_OFF_LEN            5
#define ITTY_MAP_OFF_ID             9       /* untraced 32-bit identity hash ID */
#define ITTY_MAP_SIZE               16
#define ITTY_MAP_INIT_CAP           4

#define ITTY_CLO_OFF_ENV            1
#define ITTY_CLO_OFF_FNID           5
#define ITTY_CLO_SIZE               16

#define ITTY_ENV_OFF_PARENT         1
#define ITTY_ENV_OFF_SLOTS          5

#define ITTY_RAWBUF_OFF_DATA        1
#define ITTY_VALBUF_OFF_DATA        1

/* Resizable buffer initial capacities */
#define ITTY_STR_INIT_CAP           8
#define ITTY_VEC_INIT_CAP           4
#define ITTY_RAWBUF_MAX_CAP         0x00FFFFFF  /* 24-bit header count limit */
#define ITTY_VALBUF_MAX_CAP         0x003FFFFF  /* 4 * cap fits in 24-bit bytes */

/* ----------------------------------------------------------------------------
 * GC Context Struct (`itty_gc_ctx`, 64 bytes, 16-byte aligned)
 * ---------------------------------------------------------------------------- */
#define ITTY_GC_OFF_FROM_BASE       0x00
#define ITTY_GC_OFF_FROM_LIMIT      0x04
#define ITTY_GC_OFF_ALLOC_PTR       0x08
#define ITTY_GC_OFF_TO_BASE         0x0C
#define ITTY_GC_OFF_TO_LIMIT        0x10
#define ITTY_GC_OFF_ROOTS_PTR       0x14
#define ITTY_GC_OFF_ROOTS_COUNT     0x18
#define ITTY_GC_OFF_VSTACK_BASE     0x1C
#define ITTY_GC_OFF_VSTACK_PTR      0x20
#define ITTY_GC_OFF_CSTACK_BASE     0x24
#define ITTY_GC_OFF_CSTACK_PTR      0x28
#define ITTY_GC_OFF_GC_COUNT        0x2C
#define ITTY_GC_OFF_SCRATCH0        0x30
#define ITTY_GC_OFF_SCRATCH1        0x34
#define ITTY_GC_OFF_SCRATCH2        0x38
#define ITTY_GC_OFF_SCRATCH3        0x3C
#define ITTY_GC_CTX_SIZE            0x40

/* Call stack frame layout (12 bytes per frame) */
#define ITTY_CFRAME_OFF_IP          0x00
#define ITTY_CFRAME_OFF_ENV         0x04
#define ITTY_CFRAME_OFF_VSP         0x08
#define ITTY_CFRAME_SIZE            0x0C

#endif /* ITTY_VAL_H */
