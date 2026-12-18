/*
 * ============================================================================
 * Itty Compiler — Internal Context, Tables & Host Ops Vtable (`itty_comp.h`)
 * ============================================================================
 * RULE: Pure #define integer/hex expressions and C-style comments only.
 * ============================================================================
 */

#ifndef ITTY_COMP_H
#define ITTY_COMP_H

#include "itty_val.h"
#include "itty_bc.h"

/* ----------------------------------------------------------------------------
 * Host Ops Vtable (`itty_host_ops`, 20 bytes)
 *   +0x00: read_file(a0=host_ctx, a1=abs_path_cstr, a2=dst_buf, a3=max_bytes)
 *            -> a0 = bytes_read (>= 0), -1 (ERR_LOAD), or -2 (ERR_RESOURCE)
 *   +0x04: write_stdout(a0=host_ctx, a1=bytes_ptr, a2=len)
 *   +0x08: write_error(a0=host_ctx, a1=cstr)
 *   +0x0C: yield(a0=host_ctx)  (may be 0 / NULL)
 *   +0x10: call_ext(a0=vm, a1=bi_id, a2=args_ptr, a3=argc) -> (a0=val, a1=err)
 *            (may be 0 / NULL; handles bi_id >= ITTY_BI_EXT_BASE)
 * ---------------------------------------------------------------------------- */
#define ITTY_HOST_OFF_READ_FILE     0x00
#define ITTY_HOST_OFF_WRITE_STDOUT  0x04
#define ITTY_HOST_OFF_WRITE_ERROR   0x08
#define ITTY_HOST_OFF_YIELD         0x0C
#define ITTY_HOST_OFF_CALL_EXT      0x10

/* ----------------------------------------------------------------------------
 * Implementation Limits
 * ---------------------------------------------------------------------------- */
#define COMP_MAX_MODS               64
#define COMP_MAX_IMPS               256
#define COMP_MAX_SCOPES             512
#define COMP_MAX_VARS               1024
#define COMP_MAX_FIXUPS             2048
#define COMP_MAX_SYMS               512
#define COMP_MAX_FNS                256
#define COMP_MAX_CINTS              512
#define COMP_MAX_CSTRS              512
#define COMP_MAX_LOOP_JMPS          128
#define COMP_MAX_PARSE_DEPTH        64
#define COMP_MAX_IMPORT_DEPTH       32
#define COMP_STR_DECODE_CAP         2048
#define COMP_SYM_BUCKETS            64
#define COMP_NONE                   0xFFFF

/* Module DFS states */
#define MOD_STATE_UNSEEN            0
#define MOD_STATE_VISITING          1
#define MOD_STATE_VISITED           2

/* Import target kinds */
#define IMP_KIND_USER               0
#define IMP_KIND_STD                1
#define IMP_KIND_OPFUNCS            2
#define IMP_KIND_TIME               3
#define IMP_KIND_FILE               4
#define IMP_KIND_DOS                5
#define IMP_KIND_VIDEO              6
#define IMP_KIND_INPUT              7
#define IMP_KIND_KEYCODES           8
#define IMP_KIND_CP437              9
#define IMP_KIND_AUDIO              10
#define IMP_KIND_LED                11
#define IMP_KIND_SYS                12
#define IMP_KIND_SERIAL             13
#define IMP_KIND_DRAW               14
#define IMP_KIND_RNG                15

/* ----------------------------------------------------------------------------
 * Scratch Record Layouts
 * ---------------------------------------------------------------------------- */
/* SymEntry (8 B): next_u16(+0), len_u16(+2), str_ptr(+4) */
#define SYM_OFF_NEXT                0x00
#define SYM_OFF_LEN                 0x02
#define SYM_OFF_PTR                 0x04
#define SYM_SIZE                    0x08

/* CompMod (32 B) */
#define CMOD_OFF_PATH_PTR           0x00    /* NUL-terminated abs path */
#define CMOD_OFF_STATE              0x04    /* u16: MOD_STATE_* */
#define CMOD_OFF_POST_IDX           0x06    /* u16: DFS post-order index */
#define CMOD_OFF_ROOT_SCOPE         0x08    /* u16: scope_id */
#define CMOD_OFF_IMP_HEAD           0x0A    /* u16: head CompImp or 0xFFFF */
#define CMOD_OFF_IMP_TAIL           0x0C    /* u16: tail CompImp or 0xFFFF */
#define CMOD_OFF_VAR_COUNT          0x0E    /* u16: module-level var count */
#define CMOD_OFF_ENTRY_IP           0x10    /* u32: start byte offset in code_buf */
#define CMOD_OFF_CODE_END_IP        0x14    /* u32: end byte offset in code_buf */
#define CMOD_OFF_PATH_STR_OFF       0x18    /* u32: NUL-term path offset in str_data */
#define CMOD_SIZE                   0x20

/* CompImp (16 B) */
#define CIMP_OFF_NEXT               0x00    /* u16 */
#define CIMP_OFF_PREFIX_SYM         0x02    /* u16 (COMP_NONE if unqualified) */
#define CIMP_OFF_TARGET_KIND        0x04    /* u16: IMP_KIND_* */
#define CIMP_OFF_TARGET_ID          0x06    /* u16: mod_idx (if USER) */
#define CIMP_OFF_RAW_PATH_PTR       0x08    /* ptr to raw path bytes in pool */
#define CIMP_OFF_RAW_PATH_LEN       0x0C    /* u16 */
#define CIMP_OFF_LINE               0x0E    /* u16: 1-based source line */
#define CIMP_SIZE                   0x10

/* CompScope (12 B) */
#define CSCOPE_OFF_PARENT           0x00    /* u16 (COMP_NONE at module root) */
#define CSCOPE_OFF_MOD_IDX          0x02    /* u16 */
#define CSCOPE_OFF_VAR_HEAD         0x04    /* u16 */
#define CSCOPE_OFF_VAR_COUNT        0x06    /* u16 */
#define CSCOPE_OFF_IS_FUN           0x08    /* u16 */
#define CSCOPE_SIZE                 0x0C

/* CompVar (8 B) */
#define CVAR_OFF_NEXT               0x00    /* u16 */
#define CVAR_OFF_SYM_ID             0x02    /* u16 */
#define CVAR_OFF_SLOT_IDX           0x04    /* u16 */
#define CVAR_OFF_LINE               0x06    /* u16: 1-based source line */
#define CVAR_SIZE                   0x08

/* CompFixup (16 B) */
#define CFIX_OFF_BC_OFF             0x00    /* u32 */
#define CFIX_OFF_SCOPE_ID           0x04    /* u16 */
#define CFIX_OFF_SYM_ID             0x06    /* u16 */
#define CFIX_OFF_IS_ASSIGN          0x08    /* u8: FIX_* kind */
#define CFIX_OFF_FIELD_SYM          0x0A    /* u16: field sym_id (for FIX_DOT_*) */
#define CFIX_OFF_LINE               0x0C    /* u16: 1-based source line */
#define CFIX_SIZE                   0x10

/* Fixup kinds stored in CFIX_OFF_IS_ASSIGN */
#define FIX_GET                     0       /* 3B id read */
#define FIX_SET                     1       /* 3B id assign */
#define FIX_DOT_GET                 2       /* 6B [3B id][3B OP_GET_FIELD] */
#define FIX_DOT_SET                 3       /* 3B id base of id.field = rhs */

/* Stdlib symbol kinds returned by comp_lookup_stdlib */
#define STDLIB_SYM_BUILTIN          0       /* a1 = bi_id */
#define STDLIB_SYM_INT              1       /* a1 = raw 31-bit signed int */

/* Resolved export kinds returned by _lookup_mod_export / _match_unqual_import */
#define EXP_KIND_USER_VAR           0       /* a1 = post_idx, a2 = slot_idx */
#define EXP_KIND_BUILTIN            1       /* a2 = bi_id */
#define EXP_KIND_CONST_INT          2       /* a2 = raw 31-bit signed int */

/* CompLoopJmp (8 B): pending break/continue jump patched at loop close */
#define CLJMP_OFF_JMP_OFF           0x00    /* u32: OP_JMP offset (OP_POP_ENVS count at -1) */
#define CLJMP_OFF_FROM_SCOPE        0x04    /* u16: cur_scope at break/continue */
#define CLJMP_OFF_IS_BREAK          0x06    /* u16: 1 = break, 0 = continue */
#define CLJMP_SIZE                  0x08

/* Last expression kinds stored in COMP_OFF_LAST_EXPR_KIND */
#define EXPR_KIND_NONE              0
#define EXPR_KIND_INDEX             1       /* ended with unparen OP_INDEX_GET */
#define EXPR_KIND_ID                2       /* ended with unparen bare id */
#define EXPR_KIND_DOT               3       /* ended with unparen OP_GET_FIELD (non-id base) */
#define EXPR_KIND_DOT_ID            4       /* ended with unparen OP_GET_FIELD on bare id */

/* ----------------------------------------------------------------------------
 * Compiler Context (`CompCtx`, 256 bytes at base of scratch_buf)
 * ---------------------------------------------------------------------------- */
#define COMP_OFF_HOST_OPS           0x00
#define COMP_OFF_HOST_CTX           0x04
#define COMP_OFF_OUT_BUF            0x08
#define COMP_OFF_OUT_CAP            0x0C
#define COMP_OFF_SCRATCH_CUR        0x10    /* upward bump ptr */
#define COMP_OFF_SCRATCH_END        0x14    /* upper limit of scratch_buf */
#define COMP_OFF_DEFERRED_ERR       0x18    /* deferred ERR_NAME / ERR_CALL */
#define COMP_OFF_PARSE_DEPTH        0x1C
#define COMP_OFF_IMPORT_DEPTH       0x20
#define COMP_OFF_CUR_MOD            0x24    /* u32: active mod_idx */
#define COMP_OFF_CUR_SCOPE          0x28    /* u32: active scope_id */

/* Table pointers & counts */
#define COMP_OFF_SYM_BUCKETS        0x2C    /* u16[64] */
#define COMP_OFF_SYMS               0x30    /* SymEntry[COMP_MAX_SYMS] */
#define COMP_OFF_NUM_SYMS           0x34
#define COMP_OFF_MODS               0x38    /* CompMod[COMP_MAX_MODS] */
#define COMP_OFF_NUM_MODS           0x3C
#define COMP_OFF_POST_ORDER         0x40    /* u16[COMP_MAX_MODS] */
#define COMP_OFF_NUM_POST           0x44
#define COMP_OFF_IMPS               0x48    /* CompImp[COMP_MAX_IMPS] */
#define COMP_OFF_NUM_IMPS           0x4C
#define COMP_OFF_SCOPES             0x50    /* CompScope[COMP_MAX_SCOPES] */
#define COMP_OFF_NUM_SCOPES         0x54
#define COMP_OFF_VARS               0x58    /* CompVar[COMP_MAX_VARS] */
#define COMP_OFF_NUM_VARS           0x5C
#define COMP_OFF_FIXUPS             0x60    /* CompFixup[COMP_MAX_FIXUPS] */
#define COMP_OFF_NUM_FIXUPS         0x64

/* Output-bound staging buffers (in scratch_buf) */
#define COMP_OFF_FNS                0x68    /* FnMeta[COMP_MAX_FNS] */
#define COMP_OFF_NUM_FNS            0x6C
#define COMP_OFF_CINTS              0x70    /* u32[COMP_MAX_CINTS] */
#define COMP_OFF_NUM_CINTS          0x74
#define COMP_OFF_CSTRS              0x78    /* StrMeta[COMP_MAX_CSTRS] */
#define COMP_OFF_NUM_CSTRS          0x7C
#define COMP_OFF_STR_DATA           0x80    /* raw string literal bytes */
#define COMP_OFF_STR_DATA_LEN       0x84
#define COMP_OFF_STR_DATA_CAP       0x88
#define COMP_OFF_CODE_BUF           0x8C    /* bytecode stream */
#define COMP_OFF_CODE_LEN           0x90
#define COMP_OFF_CODE_CAP           0x94
#define COMP_OFF_STR_DECODE_BUF     0x98    /* lex decode buf (2 KB) */
#define COMP_OFF_SRC_BUF            0x9C    /* shared single-file read buf */
#define COMP_OFF_SRC_BUF_CAP        0xA0

/* Embedded lexer context (32 B) + 2-token lookahead (cur + peek, 48 B) */
#define COMP_OFF_LEX_CTX            0xA4    /* 32 B: 0xA4..0xC3 */
#define COMP_OFF_CUR_TOK            0xC4    /* 24 B: 0xC4..0xDB */
#define COMP_OFF_PEEK_TOK           0xDC    /* 24 B: 0xDC..0xF3 */
#define COMP_OFF_HAS_PEEK           0xF4    /* u32: 0 or 1 */
#define COMP_OFF_LAST_EXPR_KIND     0xF8    /* u32: EXPR_KIND_* */
#define COMP_OFF_LAST_FIXUP_IDX     0xFC    /* u16: fixup idx for EXPR_KIND_ID/DOT_ID */
#define COMP_OFF_LAST_FIELD_CSTR    0xFE    /* u16: cstr idx for EXPR_KIND_DOT/DOT_ID */
#define COMP_OFF_LINE_BUF           0x100   /* ptr to delta line table staging buf */
#define COMP_OFF_LINE_LEN           0x104   /* u32: current line table byte len */
#define COMP_OFF_LINE_CAP           0x108   /* u32: line table capacity */
#define COMP_OFF_LAST_LINE_IP       0x10C   /* u32: code_len of last emitted line entry */
#define COMP_OFF_LAST_LINE_NUM      0x110   /* u32: line number of last emitted entry (0=none) */
#define COMP_OFF_EMIT_LINE          0x114   /* u32: active source line for bytecode */
#define COMP_OFF_DEFERRED_MOD       0x118   /* u16: mod_idx for deferred error */
#define COMP_OFF_DEFERRED_LINE      0x11A   /* u16: source line for deferred error */
#define COMP_OFF_ERR_PATH           0x11C   /* ptr to NUL-term path for error reporting */
#define COMP_OFF_ERR_LINE           0x120   /* u32: 1-based line for error reporting (0=none) */
#define COMP_OFF_LOOP_JMPS          0x124   /* CompLoopJmp[COMP_MAX_LOOP_JMPS] */
#define COMP_OFF_NUM_LOOP_JMPS      0x128   /* u32: active loop jump stack count */
#define COMP_OFF_LOOP_DEPTH         0x12C   /* u32: enclosing loop depth (0 outside / in fun) */
#define COMP_MAX_EXT_MODS           32
#define COMP_OFF_NUM_EXT_MODS       0x130   /* u32: count of unique imported .imod IDs */
#define COMP_OFF_EXT_MODS           0x134   /* u8[32]: unique imported mod_ids (0x134..0x153) */
#define COMP_CTX_SIZE               0x160   /* 352 B */

#endif /* ITTY_COMP_H */
