/*
 * ============================================================================
 * Itty Compiler & VM — Bytecode Blob ("ITBC"), Opcodes, Builtins & Lexer ABI
 * ============================================================================
 * RULE: Pure #define integer/hex expressions and C-style comments only
 *       (safe for direct #include in `.S` RISC-V assembly).
 *
 * Reference: oasis32/README.md §5–§6, README.md §Grammar & §Standard Library
 * ============================================================================
 */

#ifndef ITTY_BC_H
#define ITTY_BC_H

/* ----------------------------------------------------------------------------
 * Self-Contained Position-Independent Bytecode Image Header ("ITBC", 64 B)
 * All offsets are byte offsets relative to `blob_base`.
 * ---------------------------------------------------------------------------- */
#define ITBC_MAGIC                  0x43425449  /* ASCII "ITBC" little-endian */
#define ITBC_HDR_OFF_MAGIC          0x00
#define ITBC_HDR_OFF_TOTAL_SIZE     0x04        /* 4-byte aligned total bytes */
#define ITBC_HDR_OFF_NUM_MODS       0x08
#define ITBC_HDR_OFF_NUM_FNS        0x0C
#define ITBC_HDR_OFF_NUM_CINTS      0x10
#define ITBC_HDR_OFF_NUM_CSTRS      0x14
#define ITBC_HDR_OFF_MODS_OFF       0x18        /* -> ModMeta[num_mods] */
#define ITBC_HDR_OFF_FNS_OFF        0x1C        /* -> FnMeta[num_fns] */
#define ITBC_HDR_OFF_CINTS_OFF      0x20        /* -> uint32_t[num_cints] */
#define ITBC_HDR_OFF_CSTRS_OFF      0x24        /* -> StrMeta[num_cstrs] */
#define ITBC_HDR_OFF_CODE_OFF       0x28        /* -> byte-stream bytecode */
#define ITBC_HDR_OFF_CODE_LEN       0x2C
#define ITBC_HDR_OFF_LINES_OFF      0x30        /* -> delta line table bytes */
#define ITBC_HDR_OFF_LINES_LEN      0x34
#define ITBC_HDR_OFF_NUM_EXT_MODS   0x38        /* count of imported .imod IDs */
#define ITBC_HDR_OFF_EXT_MODS_OFF   0x3C        /* -> u8 ext_mod_ids[num_ext_mods] */
#define ITBC_HDR_SIZE               0x40        /* 64 B (16-byte aligned) */

/* ----------------------------------------------------------------------------
 * Position-Independent Native Extension Module Header ("IMOD", 20 B + fn_offs)
 * Bundled consecutively at align16(itbc_base + itbc_total_size).
 * ---------------------------------------------------------------------------- */
#define IMOD_MAGIC                  0x444F4D49  /* ASCII "IMOD" little-endian */
#define IMOD_HDR_OFF_MAGIC          0x00        /* u32: IMOD_MAGIC */
#define IMOD_HDR_OFF_MOD_ID         0x04        /* u16: extension module ID (1..255) */
#define IMOD_HDR_OFF_FN_COUNT       0x06        /* u16: exported function count */
#define IMOD_HDR_OFF_TOTAL_SIZE     0x08        /* u32: 16-byte aligned total size */
#define IMOD_HDR_OFF_INIT_OFF       0x0C        /* u32: init(vm, state) off from base, or 0 */
#define IMOD_HDR_OFF_STATE_SIZE     0x10        /* u32: pre-heap zeroed state bytes, or 0 */
#define IMOD_HDR_OFF_FN_OFFS        0x14        /* u32[fn_count]: offsets from mod_base */
#define IMOD_HDR_SIZE               0x14        /* 20 B fixed prefix */

/* Native Extension Module IDs (mod_id = 0 reserved for core std/opfuncs) */
#define ITTY_MOD_CORE               0
#define ITTY_MOD_TIME               1           /* /lib/itty/time.imod */
#define ITTY_MOD_FILE               2           /* /lib/itty/file.imod */
#define ITTY_MOD_DOS                3           /* /lib/itty/dos.imod */
#define ITTY_MOD_VIDEO              4           /* /lib/itty/video.imod */
#define ITTY_MOD_INPUT              5           /* /lib/itty/input.imod */
#define ITTY_MOD_MISC               6           /* /lib/itty/misc.imod (audio/led/sys/serial) */
#define ITTY_MOD_DRAW               7           /* /lib/itty/draw.imod */
#define ITTY_MOD_RAND               8           /* /lib/itty/rand.imod */

/* ModMeta (16 B each, 4-byte aligned) */
#define ITBC_MOD_OFF_ENTRY_IP       0x00        /* start byte offset in code */
#define ITBC_MOD_OFF_CODE_END_IP    0x04        /* end byte offset in code */
#define ITBC_MOD_OFF_VAR_COUNT      0x08        /* module-scope var slots */
#define ITBC_MOD_OFF_PATH_OFF       0x0C        /* NUL-term path offset from blob_base */
#define ITBC_MOD_SIZE               0x10

/* FnMeta (8 B each, 4-byte aligned) */
#define ITBC_FN_OFF_ENTRY_IP        0x00        /* byte offset into code */
#define ITBC_FN_OFF_PARAM_COUNT     0x04        /* u16 */
#define ITBC_FN_OFF_VAR_COUNT       0x06        /* u16 */
#define ITBC_FN_SIZE                0x08

/* StrMeta (8 B each, 4-byte aligned) */
#define ITBC_STR_OFF_DATA_OFF       0x00        /* byte offset from blob_base */
#define ITBC_STR_OFF_LEN            0x04        /* raw byte length */
#define ITBC_STR_SIZE               0x08

/* ----------------------------------------------------------------------------
 * Compact Byte-Stream Bytecode Opcodes (1..3 bytes per instruction)
 * ---------------------------------------------------------------------------- */
#define OP_NOP                      0x00        /* 1B: no-op */
#define OP_POP                      0x01        /* 1B: discard vstack top */
#define OP_POP_ENV                  0x02        /* 1B: cur_env = cur_env.parent */
#define OP_RET                      0x03        /* 1B: return vstack top */
#define OP_RET_NULL                 0x04        /* 1B: return ITTY_VAL_NULL */
#define OP_HALT_MOD                 0x05        /* 1B: end of module top-level */

#define OP_CONST_I8                 0x06        /* 2B: s8 -> push (s8 << 1) */
#define OP_CONST_INT                0x07        /* 3B: u16 -> push cints[u16] */
#define OP_CONST_STR                0x08        /* 3B: u16 -> fresh Str cstrs[u16] */
#define OP_CONST_BUILTIN            0x09        /* 2B: u8 -> push VAL_BUILTIN(u8) */
#define OP_MAKE_CLOSURE             0x0A        /* 3B: u16 -> Closure(env, fn_id) */

#define OP_INIT_LOCAL               0x0B        /* 2B: u8 -> cur_env.slot[u8]=pop */
#define OP_GET_LOCAL                0x0C        /* 2B: u8 -> push cur_env.slot[u8] */
#define OP_SET_LOCAL                0x0D        /* 2B: u8 -> cur_env.slot[u8]=pop */
#define OP_GET_UPVAL                0x0E        /* 3B: d8, s8 */
#define OP_SET_UPVAL                0x0F        /* 3B: d8, s8 */
#define OP_GET_MOD                  0x10        /* 3B: m8, s8 */

#define OP_PUSH_ENV                 0x11        /* 2B: u8 -> push Env(u8 slots) */
#define OP_JMP                      0x12        /* 3B: s16 -> ip += s16 */
#define OP_JMP_IF_FALSE             0x13        /* 3B: s16 -> pop cond; if 0 jmp */
#define OP_CALL                     0x14        /* 2B: u8 -> call with argc=u8 */
#define OP_UNOP                     0x15        /* 2B: u8 bi_id -> 1-arg op */
#define OP_BINOP                    0x16        /* 2B: u8 bi_id -> 2-arg op */
#define OP_INDEX_GET                0x17        /* 1B: pop key, obj -> push obj[key] */
#define OP_INDEX_SET                0x18        /* 1B: pop val, key, obj -> obj[key]=val */
#define OP_GET_FIELD                0x19        /* 3B: u16 cstr_idx -> pop map, push map[field] */
#define OP_SET_FIELD                0x1A        /* 3B: u16 cstr_idx -> pop val, map -> map[field]=val */
#define OP_CONST_FALSE              0x1B        /* 1B: push ITTY_VAL_FALSE */
#define OP_CONST_TRUE               0x1C        /* 1B: push ITTY_VAL_TRUE */
#define OP_CONST_NULL               0x1D        /* 1B: push ITTY_VAL_NULL */
#define OP_POP_ENVS                 0x1E        /* 2B: u8 n -> pop cur_env n times */
#define OP_FOR_RANGE_INIT           0x1F        /* 3B: s16 exit -> check [cur,end,step] */
#define OP_FOR_RANGE_STEP           0x20        /* 3B: s16 top -> advance [cur,end,step] */
#define OP_FOR_ITER_NEXT            0x21        /* 4B: u8 two_vars, s16 exit -> next item */
#define OP_FOR_GEN_CHECK            0x22        /* 3B: s16 exit -> exit if gen returned null */
#define OP_RESET_ENV                0x23        /* 1B: reset cur_env slots to VAL_UNINIT */
#define OP_ALLOC_ENV                0x24        /* 2B: u8 n -> alloc Env(cur_env,n), push vstack */
#define OP_ENTER_ENV                0x25        /* 1B: activate parked Env on vstack & reset slots */
#define OP_JMP_IF_TRUE              0x26        /* 3B: s16 -> pop cond; if true jmp */
#define OP_CONST_EXT                0x27        /* 3B: u8 mod_id, u8 fn_idx -> push VAL_BUILTIN((mod_id<<8)|fn_idx) */

/* Compile-time only 3-byte placeholders (patched in-place during Phase 2) */
#define OP_UNRES_GET                0xFE        /* 3B: placeholder for id read */
#define OP_UNRES_SET                0xFF        /* 3B: placeholder for id assign */

/* ----------------------------------------------------------------------------
 * Standard Library Builtin IDs (encoded in VAL_BUILTIN: (id << 8) | 0x15)
 * ---------------------------------------------------------------------------- */
/* std module (0..34) */
#define ITTY_BI_ARGV                0
#define ITTY_BI_EXIT                1
#define ITTY_BI_PRINT               2
#define ITTY_BI_ISNULL              3
#define ITTY_BI_ISBOOL              4
#define ITTY_BI_ISINT               5
#define ITTY_BI_ISSTR               6
#define ITTY_BI_ISVEC               7
#define ITTY_BI_ISMAP               8
#define ITTY_BI_ISFUN               9
#define ITTY_BI_MULDIV              10
#define ITTY_BI_BAND                11
#define ITTY_BI_BOR                 12
#define ITTY_BI_BXOR                13
#define ITTY_BI_BNOT                14
#define ITTY_BI_SHL                 15
#define ITTY_BI_SHR_S               16
#define ITTY_BI_SHR_U               17
#define ITTY_BI_STR                 18
#define ITTY_BI_SLEN                19
#define ITTY_BI_SPUSH               20
#define ITTY_BI_SPOP                21
#define ITTY_BI_SCAT                22
#define ITTY_BI_FMT                 23
#define ITTY_BI_VEC                 24
#define ITTY_BI_VLEN                25
#define ITTY_BI_VPUSH               26
#define ITTY_BI_VPOP                27
#define ITTY_BI_MAP                 28
#define ITTY_BI_MLEN                29
#define ITTY_BI_MHAS                30
#define ITTY_BI_MGETDEF             31
#define ITTY_BI_MDEL                32
#define ITTY_BI_MKEYS               33
#define ITTY_BI_FAIL                34
#define ITTY_BI_SRESERVE            35
#define ITTY_BI_SCLEAR              36
#define ITTY_BI_VRESERVE            37
#define ITTY_BI_VCLEAR              38
/* opfuncs module (39..59) */
#define ITTY_BI_EQ                  39
#define ITTY_BI_NE                  40
#define ITTY_BI_AND                 41
#define ITTY_BI_OR                  42
#define ITTY_BI_NOT                 43
#define ITTY_BI_ADD                 44
#define ITTY_BI_SUB                 45
#define ITTY_BI_MUL                 46
#define ITTY_BI_DIV                 47
#define ITTY_BI_MOD                 48
#define ITTY_BI_NEG                 49
#define ITTY_BI_LT                  50
#define ITTY_BI_LE                  51
#define ITTY_BI_GT                  52
#define ITTY_BI_GE                  53
#define ITTY_BI_SGET                54
#define ITTY_BI_SSET                55
#define ITTY_BI_VGET                56
#define ITTY_BI_VSET                57
#define ITTY_BI_MGET                58
#define ITTY_BI_MSET                59
#define ITTY_BI_COUNT               60

/* External / binding module builtin IDs (dispatched via host_ops->call_ext) */
#define ITTY_BI_EXT_BASE            60
/* time module (60..64) */
#define ITTY_BI_TIME_MS             60
#define ITTY_BI_TIME_US             61
#define ITTY_BI_TIME_ELAPSED        62
#define ITTY_BI_TIME_SLEEP_MS       63
#define ITTY_BI_TIME_SLEEP_US       64
/* file module (65..84) */
#define ITTY_BI_FILE_ERR_STR        65
#define ITTY_BI_FILE_OPEN           66
#define ITTY_BI_FILE_CREATE         67
#define ITTY_BI_FILE_CLOSE          68
#define ITTY_BI_FILE_READ_INTO      69
#define ITTY_BI_FILE_WRITE          70
#define ITTY_BI_FILE_SEEK           71
#define ITTY_BI_FILE_TELL           72
#define ITTY_BI_FILE_TRUNCATE       73
#define ITTY_BI_FILE_READ_ALL       74
#define ITTY_BI_FILE_READ_ALL_INTO  75
#define ITTY_BI_FILE_WRITE_ALL      76
#define ITTY_BI_FILE_APPEND_ALL     77
#define ITTY_BI_FILE_STAT           78
#define ITTY_BI_FILE_LISTDIR        79
#define ITTY_BI_FILE_MKDIR          80
#define ITTY_BI_FILE_REMOVE         81
#define ITTY_BI_FILE_MOVE           82
#define ITTY_BI_FILE_GETCWD         83
#define ITTY_BI_FILE_CHDIR          84
/* oasis32-dos module (85..92) */
#define ITTY_BI_DOS_YIELD           85
#define ITTY_BI_DOS_SET_GUI_ENABLED 86
#define ITTY_BI_DOS_IS_GUI_ENABLED  87
#define ITTY_BI_DOS_CONSOLE_CLEAR   88
#define ITTY_BI_DOS_SET_BUSY_PROMPT 89
#define ITTY_BI_DOS_RESP_SET_EN     90
#define ITTY_BI_DOS_RESP_READ       91
#define ITTY_BI_DOS_RESP_TRY_READ   92
/* gfx module (93..129) */
#define ITTY_BI_GFX_FRAME_COUNT     93
#define ITTY_BI_GFX_WAIT_VSYNC      94
#define ITTY_BI_GFX_GET_CTRL        95
#define ITTY_BI_GFX_SET_CTRL        96
#define ITTY_BI_GFX_FB_CLEAR        97
#define ITTY_BI_GFX_FB_WRITE_RANGE  98
#define ITTY_BI_GFX_FB_READ_RANGE   99
#define ITTY_BI_GFX_FB_WRITE_RECT   100
#define ITTY_BI_GFX_FB_READ_RECT    101
#define ITTY_BI_GFX_TEXT_WRITE_RNG  102
#define ITTY_BI_GFX_TEXT_READ_RNG   103
#define ITTY_BI_GFX_TEXT_WRITE_RECT 104
#define ITTY_BI_GFX_TEXT_READ_RECT  105
#define ITTY_BI_GFX_ATTR_WRITE_RNG  106
#define ITTY_BI_GFX_ATTR_READ_RNG   107
#define ITTY_BI_GFX_ATTR_WRITE_RECT 108
#define ITTY_BI_GFX_ATTR_READ_RECT  109
#define ITTY_BI_GFX_FONT_WRITE      110
#define ITTY_BI_GFX_FONT_READ       111
#define ITTY_BI_GFX_FONT_RESET      112
#define ITTY_BI_GFX_TEXT_CLEAR      113
#define ITTY_BI_GFX_TEXT_PUTC       114
#define ITTY_BI_GFX_TEXT_PUTS       115
#define ITTY_BI_GFX_TEXT_SET_CUR    116
#define ITTY_BI_GFX_TEXT_CUR_COL    117
#define ITTY_BI_GFX_TEXT_CUR_ROW    118
#define ITTY_BI_GFX_TEXT_CUR_STATE  119
#define ITTY_BI_GFX_TEXT_SCROLL_UP  120
#define ITTY_BI_GFX_TEXT_SCROLL_DN  121
#define ITTY_BI_GFX_TEXT_SET_ATTR   122
#define ITTY_BI_GFX_TEXT_GET_ATTR   123
#define ITTY_BI_GFX_SPRITE_SET      124
#define ITTY_BI_GFX_SPRITE_MOVE     125
#define ITTY_BI_GFX_SPRITE_DISABLE  126
#define ITTY_BI_GFX_SPRITE_DIS_ALL  127
#define ITTY_BI_GFX_SPRITE_PAT_WR   128
#define ITTY_BI_GFX_SPRITE_PAT_RD   129
/* input module (130..146) */
#define ITTY_BI_INP_KEY_READ        130
#define ITTY_BI_INP_KEY_TRY_READ    131
#define ITTY_BI_INP_KEY_FLUSH       132
#define ITTY_BI_INP_KEY_STATE       133
#define ITTY_BI_INP_KEY_TO_ASCII    134
#define ITTY_BI_INP_KEY_SET_REPEAT  135
#define ITTY_BI_INP_KEY_REP_DELAY   136
#define ITTY_BI_INP_KEY_REP_RATE    137
#define ITTY_BI_INP_MPOS_READ       138
#define ITTY_BI_INP_MPOS_TRY_READ   139
#define ITTY_BI_INP_MPOS_DRAIN      140
#define ITTY_BI_INP_MPOS_FLUSH      141
#define ITTY_BI_INP_MBTN_READ       142
#define ITTY_BI_INP_MBTN_TRY_READ   143
#define ITTY_BI_INP_MBTN_FLUSH      144
#define ITTY_BI_INP_MOUSE_STATE     145
#define ITTY_BI_INP_MOUSE_SET_POS   146
/* audio module (147..148) */
#define ITTY_BI_AUDIO_TONE          147
#define ITTY_BI_AUDIO_STOP          148
/* led module (149..150) */
#define ITTY_BI_LED_WRITE           149
#define ITTY_BI_LED_READ            150
/* sys module (151..156) */
#define ITTY_BI_SYS_BIOS_VER        151
#define ITTY_BI_SYS_DOS_VER         152
#define ITTY_BI_SYS_RESTART         153
#define ITTY_BI_SYS_GC              154
#define ITTY_BI_SYS_HEAP_FREE       155
#define ITTY_BI_SYS_HEAP_USED       156
/* serial module (157..165) */
#define ITTY_BI_SER_READ_BYTE       157
#define ITTY_BI_SER_TRY_READ_BYTE   158
#define ITTY_BI_SER_WRITE_BYTE      159
#define ITTY_BI_SER_TRY_WRITE_BYTE  160
#define ITTY_BI_SER_TRY_READ_INTO   161
#define ITTY_BI_SER_WRITE           162
#define ITTY_BI_SER_TRY_WRITE       163
#define ITTY_BI_SER_GET_STATS       164
#define ITTY_BI_SER_RESET_STATS     165
#define ITTY_BI_EXT_END             166

/* ----------------------------------------------------------------------------
 * Lexer Token Kinds
 * ---------------------------------------------------------------------------- */
#define TOK_EOF                     0
#define TOK_ID                      1
#define TOK_INT                     2
#define TOK_STR                     3
#define TOK_LPAREN                  4           /* ( */
#define TOK_RPAREN                  5           /* ) */
#define TOK_LCURLY                  6           /* { */
#define TOK_RCURLY                  7           /* } */
#define TOK_COMMA                   8           /* , */
#define TOK_SEMI                    9           /* ; */
#define TOK_EQUAL                   10          /* = */
#define TOK_KW_IMP                  11          /* imp */
#define TOK_KW_FUN                  12          /* fun */
#define TOK_KW_VAR                  13          /* var */
#define TOK_KW_RET                  14          /* ret */
#define TOK_KW_IF                   15          /* if */
#define TOK_KW_ELSE                 16          /* else */
#define TOK_KW_WHILE                17          /* while */
#define TOK_PLUS                    18          /* + */
#define TOK_MINUS                   19          /* - */
#define TOK_STAR                    20          /* * */
#define TOK_SLASH                   21          /* / */
#define TOK_PERCENT                 22          /* % */
#define TOK_BANG                    23          /* ! */
#define TOK_EQEQ                    24          /* == */
#define TOK_NEQ                     25          /* != */
#define TOK_LT                      26          /* < */
#define TOK_LE                      27          /* <= */
#define TOK_GT                      28          /* > */
#define TOK_GE                      29          /* >= */
#define TOK_ANDAND                  30          /* && */
#define TOK_OROR                    31          /* || */
#define TOK_LBRACK                  32          /* [ */
#define TOK_RBRACK                  33          /* ] */
#define TOK_DOT                     34          /* . */
#define TOK_KW_TRUE                 35          /* true */
#define TOK_KW_FALSE                36          /* false */
#define TOK_KW_NULL                 37          /* null */
#define TOK_KW_BREAK                38          /* break */
#define TOK_KW_CONTINUE             39          /* continue */
#define TOK_KW_FOR                  40          /* for */
#define TOK_KW_IN                   41          /* in */
#define TOK_KW_BY                   42          /* by */
#define TOK_DOTDOT                  43          /* .. */
#define TOK_KW_ASSERT               44          /* assert */

/* ----------------------------------------------------------------------------
 * Lexer Context (`itty_lex_ctx`, 32 bytes) & Token (`itty_tok`, 24 bytes)
 * ---------------------------------------------------------------------------- */
#define ITTY_LEX_OFF_SRC_PTR        0x00
#define ITTY_LEX_OFF_SRC_END        0x04
#define ITTY_LEX_OFF_CUR_PTR        0x08
#define ITTY_LEX_OFF_LINE           0x0C
#define ITTY_LEX_OFF_COL            0x10
#define ITTY_LEX_OFF_STR_BUF        0x14
#define ITTY_LEX_OFF_STR_CAP        0x18
#define ITTY_LEX_CTX_SIZE           0x20

#define ITTY_TOK_OFF_KIND           0x00        /* TOK_* */
#define ITTY_TOK_OFF_VAL            0x04        /* ptr (ID/STR) or tagged fixnum (INT) */
#define ITTY_TOK_OFF_LEN            0x08        /* byte length (ID/STR) */
#define ITTY_TOK_OFF_LINE           0x0C        /* 1-based start line */
#define ITTY_TOK_OFF_COL            0x10        /* 1-based start col */
#define ITTY_TOK_SIZE               0x18

#endif /* ITTY_BC_H */
