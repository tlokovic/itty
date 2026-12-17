# Oasis32 Itty Compiler & VM — Design & Architecture

**Design Document for a Bare-Metal RV32IMAC `itty` Bytecode Compiler (`ittyc`), Runtime VM Stub (`OAEX`), and Conformance Test Runner**

This document captures the agreed architecture for implementing the `itty` programming language (defined in [`../README.md`](../README.md), with Python reference implementation [`../python/itty.py`](../python/itty.py) and data-driven conformance suite [`../itty_tests.txt`](../itty_tests.txt)) for **Oasis32** as an out-of-tree client of the Oasis32 SDK.

---

## 1. Goal & System Envelope

### Goal
1. Build a conforming, bare-metal RV32IMAC **bytecode compiler (`ittyc`)**, **compact external VM/GC runtime stub (`/lib/itty/vm_stub.bin`)**, and **position-independent native extension modules (`/lib/itty/*.imod`)** in this directory (`oasis32/`), consuming Oasis32 as an external CMake SDK.
2. Have `ittyc` produce **genuine, standalone `Oasis32 DOS` executables (`OAEX`)** by reading `/lib/itty/vm_stub.bin`, appending the compiled `"ITBC"` bytecode + constant pool, appending only the imported `/lib/itty/<name>.imod` modules, and stamping the `OAEX` header (`payload_sz` and IEEE 802.3 `crc32`).
3. Validate the Oasis32 implementation against the shared conformance suites (`../ittytests/*.ittytest` and `ittytests/*.ittytest`) via `ittytest`.

### System Envelope

| Resource | Specification | Itty Implication |
| :--- | :--- | :--- |
| **CPU** | 126 MHz `RV32IMAC_Zifencei` (hw `mul`/`mulh`/`div`/`rem`) | Hardware `mulh` enables 3-instruction 31-bit overflow checks and exact 64-bit `muldiv`; `div`/`rem` match `itty` truncation-toward-zero semantics directly. |
| **DOS User RAM (TPA)** | **392 KB** (`0x2001_0000`–`0x2007_1FFF`) | Separating `ittyc` from the VM stub gives `ittyc` the full 392 KB to compile, and gives compiled `OAEX` programs **~360–370 KB** for the GC heap (**~180–185 KB** live semi-space). |
| **Stack** | Grows down from `0x2007_2000`, **no hardware guard** | VM execution is fully iterative (explicit value & call stacks with bounds checks -> `ERR_RESOURCE`); parser recursion enforces an explicit depth cap. |
| **Alignment** | `lw`/`sw` require 4-byte alignment (else trap) | 8-byte aligned heap objects satisfy RV32 rules and give 3 free low tag bits; byte-stream bytecode reads operands byte-by-byte (zero unaligned word traps). |
| **Syscalls** | Synchronous BIOS & DOS `ecall`s (no callbacks) | Moving GC cannot trigger mid-`ecall`, so passing pointers during `ecall`s is safe. |

---

## 2. High-Level Architecture: Separate Compiler + VM Stub (`OAEX`)

Because `itty` is statically scoped, requires lexing/parsing all reachable modules before execution begins, and prioritizes **low RAM usage over raw speed**, we split the system into two small, cleanly decoupled components:

1. **`ittyc` (DOS Executable — Compiler):**
   - Loads the module graph in DFS order, lexes/parses all reachable modules (`ERR_LOAD`, `ERR_LEX`, `ERR_SYNTAX`), emits compact byte-stream bytecode + constant pool into an `"ITBC"` buffer, resolves all hoisted `var` and import fixups (`ERR_NAME`, `ERR_CALL`), records any imported native extension `mod_id`s in the `"ITBC"` header, and writes a standalone `OAEX` executable by reading `/lib/itty/vm_stub.bin`, appending `"ITBC"` and only the imported `/lib/itty/<name>.imod` files, and patching the `OAEX` header.
   - Uses the full 392 KB TPA during compilation, then exits—zero compiler code remains in RAM when the compiled program runs.
2. **`/lib/itty/vm_stub.bin` (External Runtime Stub — VM + Cheney GC + `std`/`opfuncs`):**
   - A small pre-linked `OAEX` executable installed under `/lib/itty/vm_stub.bin` containing only the bytecode VM, Cheney semi-space GC, `.imod` loader, and `std`/`opfuncs` standard library.
   - Contains **no `.bss` after its payload**; instead, `_start` locates the `"ITBC"` blob at `__payload_end`, walks any consecutive bundled `.imod` blobs via `itty_vm_imods_end`, aligns to 16 bytes, reserves a 1 KB crash-log buffer, and carves out `VmModTable`, per-module state, VM context, value stack, call stack, and Cheney semi-spaces dynamically from `[ram_base + 1024, sp - 4096)`.
3. **PIC `.imod` Native Extension Modules (`/lib/itty/<name>.imod`):**
   - Optional Oasis32/hardware/OS bindings (`time`, `file`, `dos`, `video`, `input`, `misc`) are compiled as base-0, zero-`.bss`, zero-relocation position-independent flat binaries and bundled into output `OAEX` executables only when imported (see §6.4).
4. **In-RAM Testing Mode (`ittytest`):**
   - The pure compiler core (`itty_compile`) and pure VM core (`itty_vm_run`) are linked directly into `ittytest` so unit tests and `.ittytest` conformance suites run in-memory without writing temporary `OAEX` files to SD.

### Three-Phase Pipeline

```
Phase 1: Load, Lex, Parse & Emit (ittyc — DFS over import graph)
  - Rejects ERR_LOAD (missing file, bad path, import cycle),
    ERR_LEX, and ERR_SYNTAX across ALL reachable modules first.
  - Emits compact byte-stream bytecode (1..3 B/op) into the Code Buffer,
    recording unresolved identifier sites in a temporary Fixup Table.
  - Records modules in DFS post-order.
        |
        v
Phase 2: Static Name Resolution & OAEX Packaging (ittyc)
  - Wires direct unqualified imports (first-matching-import-wins) and static
    module namespace aliases (`imp alias "mod.ity";`), filtering `_` privates.
  - Checks duplicate decls/params, module-vs-import & alias collisions,
    read-only import/export assignments (ERR_NAME), and top-level `ret` (ERR_CALL).
  - Patches every 3-byte fixup slot in-place to GET/SET_LOCAL, GET/SET_UPVAL,
    GET_MOD, or CONST_BUILTIN (and NOPs trailing OP_GET_FIELD for static
    module namespace accesses).
  - Streams `itty_vm.stub` + bytecode blob + patched OAEX header/CRC32
    (or hands the bytecode blob directly to the VM in `ittytest`).
        |
        v
Phase 3: Execution (Standalone OAEX / VM Stub)
  - Carves VM stacks + Cheney semi-spaces from remaining TPA (~360+ KB).
  - Allocates shared `argv` vector and per-module `Env` frames.
  - Runs modules in DFS post-order; returns 0, `exit(code)`, or `ERR_*`.
```

---

## 3. Memory Layout & Cheney Semi-Space GC

### Runtime TPA Layout (Compiled `OAEX` Executable)

```
0x2001_0000                                                                    0x2007_2000
+-------------+--------+----------+---------+-----------+------------+--------+----------+
| vm_stub.bin | ITBC   | Bundled  | Crash + | VmCtx +   | Cheney     | Cheney | RV32 sp  |
| .text/.ro   | + pad  | .imod(s) | ModTbl  | vstack +  | From-Space | To-    | reserve  |
| (zero .bss) | (16 B) | (if any) | + state | cstack    | (50% rem)  | Space  | (4 KB)   |
+-------------+--------+----------+---------+-----------+------------+--------+----------+
^ load_addr   ^__payload_end      ^mods_end             ^ heap_base            ^ USER_STACK_TOP
```

### Why Cheney Semi-Space (Behind a Swappable `itty_gc` Seam)
- **Why not non-moving Mark-Sweep:** `itty` allocates predominantly **variable-sized objects** (`RawBuf`, `ValBuf`, `Env`). Mark-Sweep would require a coalescing free-list allocator, lose ~20–30% RAM to fragmentation anyway, and need a mark stack that risks overflowing Oasis32's unguarded `sp`.
- **Why Cheney first over Sliding Mark-Compact:** Because `itty` has no headerless cons pairs, **every heap object begins with a 32-bit header word**, reducing Cheney's collector to **~80 lines of RV32 assembly** with **O(1) auxiliary stack**, zero fragmentation, and a 4-instruction bump allocator. With the separate compiler + stub, ~180 KB of live data holds ~10,000+ live strings/vectors/closures simultaneously.
- **Upgrade path:** Cheney and Sliding Mark-Compact are both **moving collectors** with identical root discipline. Isolating allocation and collection behind `itty_gc` (`gc_alloc_obj`, `gc_collect`, root set) allows swapping in a Sliding Mark-Compact collector (~350 KB live capacity) later without touching the compiler, VM, or stdlib.

### Cheney Collector Mechanics
- **Forwarding:** Evacuating an object overwrites word 0 in `from-space` with `(new_raw_ptr | 0x7)`. No live header ever ends in `111`, so `(w0 & 7) == 7` uniquely identifies a forwarded object.
- **Linear Scan (`O(1)` stack):** Walk `scan` from `to_base` to `to_alloc`. Every word at `scan` is a Heap Object header:
  - Bit 6 (`P = 0`, Raw): payload is `count` raw bytes; advance `scan` by `align8(4 + count)`.
  - Bit 6 (`P = 1`, Traced): payload is `count` tagged 32-bit values; evacuate/rewrite each word, then advance `scan` by `align8(4 + 4 * count)`.
- **Root Set:** Fixed VM root block (`cur_env`, `argv_vec`, `mod_envs[0..N-1]`, scratch roots `r0..r3`) + active Value Stack `[vstack_base, vstack_ptr)` + `saved_env` word of every active Call Stack frame `[cstack_base, cstack_ptr)`.

---

## 4. Value Representation (32-Bit Tagged Words, 31-Bit Unboxed Ints)

Every `itty` value is a single 32-bit word. All heap allocations are **8-byte aligned** (low 3 bits `000`).

| Low 3 Bits | Kind | Payload / Meaning |
| :--- | :--- | :--- |
| `xx0` (bit 0 = `0`) | **Integer (31-bit signed)** | `val << 1` (unboxed: `val >>_arith 1`), range `-1,073,741,824` to `+1,073,741,823`. **Zero heap allocation.** |
| `011` (`3`) | **Heap Object** | Pointer to 8-byte aligned `{ header, payload... }` (`-3(p)` = header, `+1(p)` = word 0). |
| `101` (`5`) | **Immediate** | Non-pointer constants (`bit 7 = 0`, bits `[6:3]` = subtype, bits `[31:8]` = payload). |
| `111` (`7`) | **GC Forward** | `(new_raw_ptr \| 7)` written into word 0 during GC only; never visible to VM. |

### Header & Immediate Bit Layout

```
Immediate (tag 101, bit 7 = 0):
 31                         8   7   6..3   2..0
+----------------------------+---+------+------+
|     payload (24 bits)      | 0 | sub  | 101  |
+----------------------------+---+------+------+

Heap Object Header (tag 101, bit 7 = 1, stored at -3(ptr)):
 31                         8   7   6   5..3   2..0
+----------------------------+---+---+------+------+
|   length / count (24 bits) | 1 | P | sub  | 101  |
+----------------------------+---+---+------+------+
                               ^   ^     ^      ^
                               |   |     |      +-- 101 (never 111)
                               |   |     +--------- 3-bit subtype
                               |   +--------------- P: 0 = raw bytes, 1 = traced words
                               +------------------- 1 = header marker
```

### Complete Type Table

#### Immediates (`tag = 101`, `bit 7 = 0`) — 0 Heap Bytes
| Encoding | Name | Meaning |
| :--- | :--- | :--- |
| `0x05` | `VAL_UNINIT` | Uninitialized `var` slot sentinel (triggers `ERR_NAME` on read/assign). |
| `0x0D` | `VAL_EMPTY_BUF` | Sentinel for 0-capacity `Str`/`Vec` backing buffer (and module-scope `parent_env`). |
| `(id << 8) \| 0x15` | `VAL_BUILTIN` | Standard library function ID (`0..N-1`); indexes a jump table in `.rodata`. |
| `0x1D` | `VAL_FALSE` | Boolean `false` (strict boolean type). |
| `0x25` | `VAL_TRUE` | Boolean `true` (strict boolean type). |
| `0x2D` | `VAL_NULL` | Sentinel `null` value. |

#### Heap Objects (`tag = 011`, Header at `-3(p)`, Payload Word 0 at `+1(p)`)
| Class (`P`) | Subtype | Name | Payload Layout | Aligned Size | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Raw (`0`)** | `0` | **`RawBuf`** | `cap` raw mutable bytes | `align8(4 + cap)` | Backing byte array for `Str`; `cap` is `header >> 8`. Supports `0x00..0xFF`. |
| **Traced (`1`)** | `0` | **`Str`** | `buf_ptr`, `len_fixnum` (2 W) | `16 B` | Mutable, resizable string. Preserves reference identity across `spush` growth. |
| **Traced (`1`)** | `1` | **`Vec`** | `buf_ptr`, `len_fixnum` (2 W) | `16 B` | Mutable, resizable heterogeneous vector. Reference identity (`eq` is `beq`). |
| **Traced (`1`)** | `2` | **`ValBuf`** | `cap` tagged value words | `align8(4 + 4*cap)` | Backing element array for `Vec`; `cap` is `header >> 8`. `vpop` zeroes popped slot. |
| **Traced (`1`)** | `3` | **`Closure`** | `env_ptr`, `fn_id_fixnum` (2 W) | `16 B` | User closure; `fn_id` indexes the immutable `FnMeta` table in the bytecode blob. |
| **Traced (`1`)** | `4` | **`Env`** | `parent_env`, `slot[0..n-1]` | `align8(4 + 4*(1+n))` | Lexical scope frame. |

**Resizable Buffer Growth (`spush` / `vpush`):**
When `len == cap`, allocate a new `RawBuf` (min 8 B, else `cap * 2`) or `ValBuf` (min 4 words, else `cap * 2`), copy `len` items, and update `obj.buf_ptr`. Live objects are rooted before allocation.

---

## 5. Lexer, Module Loader, Parser & Bytecode Format

### 5.1 Lexer (`itty_lex`)
Operates over a module's raw CP437 byte buffer tracking `(line, col)`:
- **Whitespace & Comments:** `0x09`, `0x0A`, `0x0D`, `0x20`; `//` skips any bytes to `0x0A` or EOF; lone `/` -> `ERR_LEX`. Outside strings/comments, bytes outside `0x21..0x7E` -> `ERR_LEX`.
- **Keywords vs. IDs:** `letter { letter | digit }`; match against the 15 keywords (`imp`, `fun`, `var`, `ret`, `if`, `else`, `while`, `for`, `in`, `by`, `break`, `continue`, `true`, `false`, `null`).
- **31-bit signed integer literals (`[ "-" ] digit { digit }`):**
  - `-` must immediately precede a digit (`ERR_LEX` otherwise); base 10 only.
  - Accumulate `acc` as `uint32_t` with limit `1073741823` (positive) or `1073741824` (`0x40000000`, negative). Before each digit `d`: check `acc > 107374182` or `(acc == 107374182 && d > limit_last_digit)` -> `ERR_LEX`.
- **String literals:** Reject unescaped `0x0A`/`0x0D` and EOF (`ERR_LEX`). Exact escapes: `\"`, `\\`, `\n`, `\r`, `\t`, `\b`, `\xHH`. Decoded bytes are appended to the Constant Pool (length-prefixed, supporting embedded `0x00`).

### 5.2 Module Graph Loader (`itty_load`)
- Normalize entry path via `lib/path:path_resolve`.
- DFS over `imp` statements keyed by canonical absolute path (`VISITING` -> `ERR_LOAD` cycle; `VISITED` -> reuse `mod_id`).
- Reject `0x00` bytes in import paths (`ERR_LOAD`). Match single-word language modules (`"std"`, `"opfuncs"`) before filesystem resolution. Resolve relative paths against the importing module's parent directory via `lib/path:path_resolve` (handles lexical `..` like `"./sub/../a.ity"` without requiring `sub/` to exist).

### 5.3 Parser & Deferred Resolution (`itty_parse`, `itty_resolve`)
Recursive descent matching `../README.md` with explicit `parse_depth <= MAX_PARSE_DEPTH` (`64` -> `ERR_RESOURCE`):
- Maintain a compile-time **Scope Tree** in the Compiler Scratch Arena.
- Entering `if`/`else`/`while` blocks emits `OP_PUSH_ENV u8` (patched to `var_count`, or `OP_NOP` + omitted `OP_POP_ENV` when `var_count == 0`).
- `fun(...) { ... }` emits a jump over the body, records `FnMeta { entry_off, param_count, var_count }`, emits `OP_MAKE_CLOSURE u16`, and terminates the body with `OP_RET_NULL` (implicit `ret null`).
- Identifier reads and assignments emit a **fixed 3-byte placeholder** (`OP_UNRES_GET`/`OP_UNRES_SET` + 2 dummy bytes) and append `{ bc_off, scope_id, sym_id, is_assign, line }` to the Fixup Table.
- **Phase 2 (after ALL reachable modules pass Phase 1):** Validate duplicate decls/params, module-vs-import collisions, top-level `ret`, and patch every 3-byte fixup slot in-place:
  - Local (`depth == 0`, `slot < 256`): `OP_GET_LOCAL u8` + `OP_NOP`.
  - Upval (`depth > 0`): `OP_GET_UPVAL d8, s8` (3 bytes exact).
  - Imported user var: `OP_GET_MOD m8, s8` (3 bytes exact).
  - Imported stdlib builtin: `OP_CONST_BUILTIN u8` + `OP_NOP`.
  - Writing to an imported binding or undeclared name -> `ERR_NAME`.

### 5.4 Compact Byte-Stream Bytecode ISA

Variable-width (1–3 bytes) byte-stream bytecode maximizes RAM density (~4–6 KB for a 1,000-line program). Multi-byte operands are little-endian and read byte-by-byte (`lbu`) to avoid unaligned traps.

| Opcode | Size | Operands | Semantics |
| :--- | :--- | :--- | :--- |
| `OP_NOP` | 1 B | — | No operation (used for 0-var block elision / fixup padding). |
| `OP_POP` | 1 B | — | Discard top of value stack (`ExprStmt`). |
| `OP_POP_ENV` | 1 B | — | `cur_env = cur_env.parent`. |
| `OP_RET` | 1 B | — | Pop return value, pop `CallFrame`, restore `ip`/`cur_env`, push return value. |
| `OP_RET_NULL` | 1 B | — | Return `VAL_NULL` (used for bare `ret;` and implicit function falloff). |
| `OP_HALT_MOD` | 1 B | — | End of module top-level code. |
| `OP_CONST_I8` | 2 B | `s8` | Push signed 8-bit integer as tagged fixnum (`s8 << 1`). |
| `OP_CONST_INT` | 3 B | `u16` | Push 31-bit tagged fixnum from `const_ints[u16]`. |
| `OP_CONST_STR` | 3 B | `u16` | Allocate fresh mutable `Str` + `RawBuf` copying `const_strs[u16]`; push. |
| `OP_CONST_BUILTIN` | 2 B | `u8` | Push immediate core `VAL_BUILTIN(u8)` (`mod_id = 0`, `std`/`opfuncs`). |
| `OP_CONST_EXT` | 3 B | `u8 mod_id, u8 fn_idx` | Push immediate extension `VAL_BUILTIN((mod_id << 8) \| fn_idx)` (`mod_id` in `1..255`). |
| `OP_MAKE_CLOSURE` | 3 B | `u16` | Allocate `Closure(cur_env, fn_id)`; push. |
| `OP_INIT_LOCAL` | 2 B | `u8` | Pop value into `cur_env.slot[u8]` (no `UNINIT` check). |
| `OP_GET_LOCAL` | 2 B | `u8` | Load `cur_env.slot[u8]`; check `!= VAL_UNINIT` (`ERR_NAME`); push. |
| `OP_SET_LOCAL` | 2 B | `u8` | Check `cur_env.slot[u8] != VAL_UNINIT`; pop & store. |
| `OP_GET_UPVAL` | 3 B | `d8, s8` | Walk `d` parents, load `slot[s]`; check `!= VAL_UNINIT`; push. |
| `OP_SET_UPVAL` | 3 B | `d8, s8` | Walk `d` parents, check `slot[s] != VAL_UNINIT`; pop & store. |
| `OP_GET_MOD` | 3 B | `m8, s8` | Load `mod_envs[m].slot[s]`; check `!= VAL_UNINIT`; push. |
| `OP_PUSH_ENV` | 2 B | `u8` | Allocate `Env(cur_env, u8)` filled with `VAL_UNINIT`; set `cur_env`. |
| `OP_JMP` | 3 B | `s16` | `ip += s16` (signed byte offset). |
| `OP_JMP_IF_FALSE` | 3 B | `s16` | Pop cond; require `VAL_TRUE`/`VAL_FALSE` (`ERR_TYPE` otherwise); if `VAL_FALSE`, `ip += s16`. |
| `OP_CALL` | 2 B | `u8` | Call with `argc = u8` args above `callee` on `vstack`. |
| `OP_UNOP` | 2 B | `u8` | Unary operator (`bi_id`). |
| `OP_BINOP` | 2 B | `u8` | Binary operator (`bi_id`). |
| `OP_INDEX_GET` | 1 B | — | Pop `key`, `obj`; push `obj[key]` (Vec/Str/Map). |
| `OP_INDEX_SET` | 1 B | — | Pop `val`, `key`, `obj`; store `obj[key] = val`. |
| `OP_GET_FIELD` | 3 B | `u16` | Pop `map`; push `map[cstrs[u16]]` (zero-alloc raw-slice lookup). |
| `OP_SET_FIELD` | 3 B | `u16` | Pop `val`, `map`; set `map[cstrs[u16]] = val` (allocs `Str` key only on new insert). |
| `OP_CONST_FALSE` | 1 B | — | Push immediate `VAL_FALSE` (`0x1D`). |
| `OP_CONST_TRUE` | 1 B | — | Push immediate `VAL_TRUE` (`0x25`). |
| `OP_CONST_NULL` | 1 B | — | Push immediate `VAL_NULL` (`0x2D`). |
| `OP_POP_ENVS` | 2 B | `u8` | Pop `cur_env = cur_env.parent` `u8` times (used by `break`/`continue`). |
| `OP_FOR_RANGE_INIT` | 3 B | `s16` | Validate `[cur, end, step]` ints (`step != 0`); exit via `s16` if empty, else push `cur`. |
| `OP_FOR_RANGE_STEP` | 3 B | `s16` | Advance `cur += step` (32-bit safe); if still in range push `cur` and jump `s16`, else fall through. |
| `OP_FOR_ITER_NEXT` | 4 B | `u8, s16` | Advance `Vec`/`Str`/`Map`/`Fun` iterator (`u8` = 2-var flag); exit via `s16` when done. |
| `OP_FOR_GEN_CHECK` | 3 B | `s16` | Exit via `s16` if 0-arg generator closure returned `VAL_NULL`. |
| `OP_RESET_ENV` | 1 B | — | Reset `cur_env.slot[0..n-1]` to `VAL_UNINIT` in-place (reused `for` `Env`). |
| `OP_ALLOC_ENV` | 2 B | `u8` | Allocate `Env(cur_env, u8)` parked on `vstack` (reused `while` `Env`). |
| `OP_ENTER_ENV` | 1 B | — | Activate parked `Env` at `vstack` top and reset its slots to `VAL_UNINIT`. |

---

## 6. VM Execution & Standard Library (`std`, `opfuncs`)

### 6.1 VM Loop & GC-Safe Calls
- **Stacks (carved after bytecode blob):**
  - `vstack`: 2,048 words (8 KB); bounds-checked on push -> `ERR_RESOURCE`.
  - `cstack`: 512 frames × 8 B = 4 KB (`{ saved_ip, saved_env }`); bounds-checked on `OP_CALL` -> `ERR_RESOURCE`.
- **`OP_CALL argc` (GC-safe):** Keep `callee` and `args[0..argc-1]` rooted on `vstack` while allocating `new_env` (for `Closure`) or executing a `Builtin`. Reload `callee` from `vstack` after `new_env` allocation before copying `args` and popping.
- **Cooperative Yield:** Decrement a step counter on backward `OP_JMP` and `OP_CALL`; every ~1,024 steps invoke `host_ops->yield(ctx)` (`DOS_SYS_YIELD` in DOS; no-op in tests).

### 6.2 `val` Module (31-Bit Tagged Fixnum Derivations on RV32IM)

With `a_tag = a << 1` and `b_tag = b << 1` (`bit 0 = 0`), every `val` integer op is compact and allocation-free:

| Operation | Exact RV32IM Sequence on Tagged Fixnums |
| :--- | :--- |
| **`isint(x)`** | `(x & 1) == 0` (1 `andi` + `seqz`). |
| **`eq`/`ne`** | Ints: `beq a, b`. Strings: compare `len`, then byte-for-byte. Vectors: `beq a, b`. Functions or mismatched types: `0`. |
| **`add(a, b, ...)`** | `sum = a_tag + b_tag`; 31-bit signed overflow iff `((a_tag ^ sum) & (b_tag ^ sum)) < 0` -> `ERR_DOMAIN`. |
| **`sub(a, b, ...)`** | `diff = a_tag - b_tag`; 31-bit signed overflow iff `((a_tag ^ b_tag) & (a_tag ^ diff)) < 0` -> `ERR_DOMAIN`. |
| **`neg(a)`** | Overflow iff `a_tag == 0x80000000` (`-2^30 << 1`) -> `ERR_DOMAIN`. Else `sub zero, a_tag`. |
| **`mul(a, b, ...)`** | `b_raw = b_tag >>_arith 1`; `lo = mul(a_tag, b_raw); hi = mulh(a_tag, b_raw)`. Since `a_tag = 2a`, `(hi, lo) = 2ab`, which fits in signed 32-bit iff `ab` fits in signed 31-bit. Overflow iff `hi != (lo >>_arith 31)` -> `ERR_DOMAIN`. Result is `lo` directly. |
| **`div(a, b)`** | If `b_tag == 0` or `(a_tag == 0x80000000 && b_tag == -2)` -> `ERR_DOMAIN`. Else `q = div(a_tag >>_arith 1, b_tag >>_arith 1)`; return `q << 1`. |
| **`mod(a, b)`** | If `b_tag == 0` -> `ERR_DOMAIN`. Else `rem(a_tag, b_tag)` directly (`(2a) % (2b) = 2(a % b)` with matching truncation sign, and RV32 `rem(0x80000000, -2)` returns `0`). |
| **`muldiv(a, b, c)`** | Unshift `a, b, c` (`srai 1`). If `c == 0` -> `ERR_DOMAIN`. Compute signed 64-bit `(hi, lo) = (mulh(a,b), mul(a,b))`, sign `neg = (hi ^ c) < 0`, unsigned 64/32 division -> `q` (early overflow if `u_hi >= u_c`). Check `q <= 0x3FFFFFFF` (if `!neg`) or `q <= 0x40000000` (if `neg`), else `ERR_DOMAIN`. Apply sign and `slli 1`. |
| **`lt`/`le`/`gt`/`ge`** | Direct signed `slt` on `a_tag`, `b_tag` (zero shifting). |
| **`band`/`bor`/`bxor`** | Direct `and`/`or`/`xor` on `a_tag`, `b_tag` (bit 0 stays `0`). |
| **`bnot(a)`** | `xori res, a_tag, -2` (flips bits 31..1, preserves bit 0 = `0`). |
| **`shl(a, n)`** | `n_raw = n_tag >>_arith 1`; `bgeu n_raw, 31, err_domain` (catches `< 0` and `> 30` in 1 branch); `sll res, a_tag, n_raw`. |
| **`shr_s(a, n)`** | Same range check; `sra res, a_tag, n_raw; andi res, res, -2`. |
| **`shr_u(a, n)`** | Same range check; `srl res, a_tag, n_raw; andi res, res, -2`. |
| **`and`/`or`/`not`** | Eager: validate every arg has `(x & 1) == 0` (`ERR_TYPE` even if an earlier arg decided the result). |
| **`str*` / `vec*`** | Unsigned `bgeu idx, len, err_domain` catches negative and OOB indices in 1 branch. `spop`/`vpop` check `len == 0` (`ERR_DOMAIN`); `vpop` zeroes the vacated `ValBuf` slot. `scat`/`fmt` always allocate a fresh `Str`. |

### 6.3 `sys` Module & Fatal Unwinding
- **`argv()`:** Returns the pre-built, GC-rooted `argv_vec` (shared `Vec` of shared `Str`s; element `0` is the canonical absolute entry path).
- **`exit(code)`:** Unwinds cleanly via `abort_jmpbuf` returning `code`.
- **`print(...)`:** Formats each arg (same as `fmt`) and emits raw bytes via `host_ops->write_stdout(ctx, ptr, len)`. Returns `0`.
- **Fatal errors (`ERR_LOAD = 1`..`ERR_FAIL = 9`):** Format `ERROR: ERR_<NAME>` and `  at <file>:<line>` frames via `host_ops->write_error` (restoring the DOS GUI on first line and teeing to `/tmp/error` on exit), restore saved `ra`/`sp`/`s0`–`s11` from `VM_OFF_JMPBUF`, and return `a0 = code`.

### 6.4 Modular VM Bindings: `/lib/itty/`, `.imod` Format & `vm_api` Contract

To keep `ittyc` small and avoid linking unused native bindings into compiled executables, the VM stub and optional native extension modules are installed under `/lib/itty/` (by `itty_installer`) and bundled selectively by `ittyc` at compile time.

#### On-System `/lib/itty/` Layout
| Path | `mod_id` | Provides Itty Module(s) |
| :--- | :--- | :--- |
| `/lib/itty/vm_stub.bin` | `0` (core) | VM + Cheney GC + `std`, `opfuncs` (always bundled) |
| `/lib/itty/time.imod` | `1` (`ITTY_MOD_TIME`) | `"time"` |
| `/lib/itty/file.imod` | `2` (`ITTY_MOD_FILE`) | `"file"` |
| `/lib/itty/dos.imod` | `3` (`ITTY_MOD_DOS`) | `"dos"` |
| `/lib/itty/video.imod` | `4` (`ITTY_MOD_VIDEO`) | `"video"` |
| `/lib/itty/input.imod` | `5` (`ITTY_MOD_INPUT`) | `"input"` |
| `/lib/itty/misc.imod` | `6` (`ITTY_MOD_MISC`) | `"audio"`, `"led"`, `"sys"`, `"serial"` |
| `/lib/itty/draw.imod` | `7` (`ITTY_MOD_DRAW`) | `"draw"` |
| `/lib/itty/ittytest` | — | On-system unit & conformance test runner |
| `/lib/itty/tests/*.ittytest` | — | Default conformance test suites for `ittytest` |

*(Compile-time constant-only modules such as `"keycodes"` and `"cp437"` emit integer constants directly and bundle no `.imod`. ID `8` (`rng.imod`) is reserved for the upcoming `rng` module.)*

#### Bundled Standalone `OAEX` Layout
The 64-byte `"ITBC"` header (`core/include/itty_bc.h`) records imported extension modules at `ITBC_HDR_OFF_NUM_EXT_MODS` (`0x38`, `u32`) and `ITBC_HDR_OFF_EXT_MODS_OFF` (`0x3C`, `u32` offset to `u8 ext_mod_ids[num_ext_mods]`). `ittyc` emits:

```
[32 B OAEX hdr][vm_stub.bin payload][ITBC][0..15 B zero pad to 16 B][mod0.imod][mod1.imod]...
```

`OAEX.payload_sz` and `OAEX.crc32` cover the entire payload (`vm_stub` + padded `ITBC` + all bundled `.imod` blobs). Compiled programs have **zero runtime dependency on `/lib/itty/`**; `ittyc` only requires `/lib/itty/vm_stub.bin` and the `.imod` files for modules actually imported by the program being compiled.

#### `.imod` Binary Format (`IMOD_MAGIC = 0x444F4D49`, `"IMOD"` LE)
Each `.imod` is a base-0, 16-byte-aligned, zero-`.bss`, zero-`.got`, zero-relocation position-independent RV32IMAC flat binary built with `itty_add_imod` (`cmake/imod.cmake`, `cmake/imod.ld.S`, compiled/linked with `-mno-relax -Wl,--no-relax` and checked by `cmake/verify_imod.py`):

| Offset | Type | Field | Constraints / Semantics |
| :--- | :--- | :--- | :--- |
| `0x00` | `u32` | `magic` | `IMOD_MAGIC` (`0x444F4D49`, ASCII `"IMOD"`). |
| `0x04` | `u16` | `mod_id` | Extension module ID (`1..255`; `0` is reserved for core). |
| `0x06` | `u16` | `fn_count` | Number of exported functions (`1..256`). |
| `0x08` | `u32` | `total_size` | Total `.imod` file size in bytes (16-byte aligned, `>= 20 + 4*fn_count`). |
| `0x0C` | `u32` | `init_off` | Byte offset from `mod_base` to `init(a0 = vm, a1 = state_ptr)`, or `0` if none. Must be 2-byte aligned and in `[hdr_end, total_size)`. |
| `0x10` | `u32` | `state_size` | Bytes of zeroed pre-heap RAM carved by `itty_vm_load_imods`, or `0` if stateless. Rounded up to 16 bytes. |
| `0x14` | `u32[fn_count]` | `fn_offs` | Byte offsets from `mod_base` to each exported function (`fn_idx = 0..fn_count-1`). Each must be 2-byte aligned and in `[hdr_end, total_size)`. |

#### Startup Loading, `VmModTable` & 2D `(mod_id, fn_idx)` Dispatch
1. `itty_vm_imods_end(itbc_blob, limit)` walks `num_ext_mods` consecutive `.imod` blobs starting at `align16(itbc_blob + itbc_total_size)` to find the end of the bundled payload.
2. `itty_vm_load_imods(itbc_blob, ram_base, ram_end)` validates every `.imod` header, rejects duplicate `mod_id`s, carves `VmModTable` and each module's zeroed `align16(state_size)` block from the pre-heap arena, and verifies every `mod_id` in `ITBC.ext_mod_ids[]` is present (`ERR_LOAD` on missing/corrupt `.imod`, `ERR_RESOURCE` on OOM).
   - `VmModTable` layout (`VM_OFF_MOD_TABLE = 0xAC` in `VmCtx`):
     - `+0x00`: `max_mod_id` (`u32`)
     - `+0x04 + mod_id * 8`: `{ u32 base, u32 state }` (`VM_MODTBL_ENTRY_SIZE = 8`)
3. `itty_vm_init_imods(vm)` invokes `base + init_off(a0 = vm, a1 = state_ptr)` for each loaded module with `init_off != 0` before running module bytecode.
4. `OP_CONST_EXT u8 mod_id, u8 fn_idx` pushes `VAL_BUILTIN(((mod_id << 8) | fn_idx))` (`(((mod_id << 8) | fn_idx) << 8) | 0x15`), supporting up to 255 extension modules × 256 functions = 65,280 builtins.
5. `itty_call_builtin` checks `bi_id >= ITTY_BI_COUNT`; for `mod_id = bi_id >> 8 != 0`, it looks up `mod_base` in `VmModTable`, bounds-checks `fn_idx = bi_id & 0xFF < fn_count`, and tail-calls `mod_base + fn_offs[fn_idx]` via `jr` (zero `ecall` overhead). Exported `.imod` functions use the same ABI as core builtins:
   - **In:** `a0 = vm`, `a1 = bi_id`, `a2 = args_ptr` (points into GC-rooted `vstack`), `a3 = argc`
   - **Out:** `a0 = result_val`, `a1 = ITTY_ERR_OK | ITTY_ERR_*`

#### `vm_api` Callback Table Contract (`VM_OFF_API_TABLE = 0xA8`)
Because `.imod` binaries have zero ELF relocations, they cannot directly `call` symbols in `vm_stub.bin`. Instead, `VmCtx` exposes a read-only pointer `VM_OFF_API_TABLE` (`0xA8`) to `itty_vm_api_table` (36 B, 9 RV32 ILP32 function pointers) and `VM_OFF_MOD_TABLE` (`0xAC`). Note that `vm == gc_ctx` (`VM_OFF_GC_CTX == 0x00`), so `a0 = vm` is passed directly as `ctx`. Hardware and OS services use `ecall` directly (`dos_abi.h` / `bios_abi.h`).

| Offset | Constant | Target | Signature (RV32 ILP32) |
| :--- | :--- | :--- | :--- |
| `0x00` | `VM_API_OFF_STR_NEW` | `itty_str_new` | `(a0 = vm, a1 = len_raw, a2 = fill_byte) -> (a0 = str_val, a1 = err)` |
| `0x04` | `VM_API_OFF_STR_RESERVE` | `itty_str_reserve` | `(a0 = vm, a1 = str_val, a2 = cap_raw) -> (a0 = str_val, a1 = err)` |
| `0x08` | `VM_API_OFF_VEC_NEW` | `itty_vec_new` | `(a0 = vm, a1 = init_cap_raw) -> (a0 = vec_val, a1 = err)` |
| `0x0C` | `VM_API_OFF_VEC_PUSH` | `itty_vec_push` | `(a0 = vm, a1 = vec_val, a2 = elem_val) -> (a0 = vec_val, a1 = err)` |
| `0x10` | `VM_API_OFF_VEC_CLEAR` | `itty_vec_clear` | `(a0 = vec_val) -> void` |
| `0x14` | `VM_API_OFF_MAP_NEW` | `itty_map_new` | `(a0 = vm) -> (a0 = map_val, a1 = err)` |
| `0x18` | `VM_API_OFF_MAP_SET_RAW_STR` | `itty_map_set_raw_str` | `(a0 = vm, a1 = map_val, a2 = ptr, a3 = len, a4 = val) -> (a0 = map_val, a1 = err)` |
| `0x1C` | `VM_API_OFF_GC_COLLECT` | `itty_gc_collect` | `(a0 = vm) -> void` |
| `0x20` | `VM_API_OFF_MOD_STATE` | `itty_vm_mod_state` | `(a0 = vm, a1 = mod_id) -> a0 = state_ptr (or 0)` |

**GC & PIC rules for `.imod` authors:**
- Any `vm_api` call that allocates (`str_new`, `str_reserve`, `vec_new`, `vec_push`, `map_new`, `map_set_raw_str`) or `gc_collect` may trigger a moving GC. Keep live heap values in `args_ptr[i]` (already rooted on `vstack`) or in `ITTY_GC_OFF_SCRATCH2`/`3` (note that `str_new`/`vec_push`/`map_set_raw_str` use `SCRATCH0`/`1` internally), and reload pointers after any allocation.
- Never use `.bss` or `.got` (enforced at link time by `imod.ld.S` and post-build by `verify_imod.py`). Use `state_size` in `.imod_hdr` for mutable per-module state, and retrieve it via `VM_API_OFF_MOD_STATE` (or directly from `VM_OFF_MOD_TABLE`).
- All intra-module symbol references must remain PC-relative (`-mno-relax -Wl,--no-relax`); jump tables or pointer tables in `.rodata` must store offsets from `_imod_base`, not absolute addresses.

---

## 7. Building & Testing (`oasis32/`)

### Repository Layout
```
itty/
  README.md                  # Repo overview & pointer to helpfiles/ spec
  helpfiles/                 # Portable Itty language spec (80-col ASCII)
  ittytests/                 # Shared portable `.ittytest` conformance suites
  python/                    # Reference Python interpreter & test driver
    itty.py
    itty_test.py
  oasis32/                   # Oasis32 bare-metal RV32IMAC implementation
    README.md                # This design document
    CMakeLists.txt           # Client CMake consuming Oasis32 SDK + itty_installer
    cmake/                   # `imod.cmake`, `imod.ld.S`, `verify_imod.py`
    core/                    # Pure RAM-testable compiler, GC, VM, .imod loader, stdlib
    vm_stub/                 # Pre-linked OAEX runtime stub (`/lib/itty/vm_stub.bin`)
    bindings/                # PIC `.imod` native modules (`time`, `file`, `dos`, `video`, `input`, `misc`)
    ittyc/                   # DOS executable compiler (`ittyc.oasis32-exe`)
    ittytest/                # DOS executable unit & conformance test runner
    helpfiles/               # Oasis32-specific helpfiles (`ittyc.txt`, `itty-*.txt`)
    ittytests/               # Oasis32-specific `.ittytest` suites (`dos`, `hw`, `video`, etc.)
```

### Out-of-Tree CMake Build
`oasis32/CMakeLists.txt` consumes Oasis32 as a client via `OASIS32_DIR` (defaulting to `../../Oasis32`):

```sh
cmake -S oasis32 -B oasis32/build -G Ninja
cmake --build oasis32/build
```

To point at a different Oasis32 checkout:
```sh
cmake -S oasis32 -B oasis32/build -G Ninja -DOASIS32_DIR=/path/to/Oasis32
```

### Host Ops Vtable & Conformance Runner (`ittytest`)
Both `ittyc` and the VM accept a small `itty_host_ops` vtable (`read_file`, `write_stdout`, `write_error`, `yield`):
- **`ittyc` (DOS):** `read_file` reads from `oafs_disk`, outputs `OAEX` via `oafs_file_write`.
- **`itty_vm.stub` (DOS):** `write_stdout`/`write_error` route to DOS console, `yield` calls `DOS_SYS_YIELD`.
- **`ittytest` (DOS):** Reads `itty_tests.txt` from OasisFS, runs each `@TEST` via an in-RAM mock VFS (built from the test's `@FILE` blocks) + canary-guarded stdout capture buffer, executing `itty_compile_to_buf` → `itty_vm_run_buf` and checking exact RC and byte-for-byte stdout.

---

## 8. Staged Implementation Roadmap

1. **Stage 0 — Out-of-Tree CMake Scaffold (Done):** Move Python files to `python/`, create `oasis32/CMakeLists.txt` + standin `ittyc` and `ittytest` DOS executables.
2. **Stage 1 — Value Representation, Cheney GC & Pure `val` Arithmetic:** `itty_val.h`, `itty_gc.S`, `itty_arith.S`, and isolated unit tests (GC forwarding, cyclic vectors, resizable `Str`/`Vec` growth, OOM, 31-bit overflow & 64-bit `muldiv`).
3. **Stage 2 — Lexer, Module Loader, Parser & Bytecode Compiler:** `itty_lex.S`, `itty_load.S`, `itty_parse.S`, `itty_resolve.S` emitting compact byte-stream bytecode, plus unit tests.
4. **Stage 3 — Bytecode VM & `val`/`sys` Builtins:** `itty_vm.S`, `itty_val_mod.S`, `itty_sys_mod.S`, `itty_fatal` unwinding.
5. **Stage 4 — Conformance Suite (`ittytest`):** Parse and execute all 119 tests in `itty_tests.txt` with 100% pass parity against `python/itty.py`.
6. **Stage 5 — `ittyc` + `itty_vm.stub` Packaging:** Pre-linked `itty_vm.stub`, `OAEX` header/CRC32 stamping in `ittyc`, end-to-end compile-and-run on Oasis32 DOS.

---

## 9. Remaining Open Questions

1. **Embedded `0x00` bytes in `sys.print(...)` under DOS:** Should we add a length-aware `DOS_CONSOLE_WRITE(ptr, len)` syscall to `Oasis32 DOS`, or chunk around `0x00` bytes over `DOS_CONSOLE_PUTS` for v1?
2. **Implementation limits (`ERR_RESOURCE`):** Confirm initial defaults (`MAX_PARSE_DEPTH = 64`, `VSTACK_CAP = 2048` words, `CSTACK_CAP = 512` frames, `MAX_MODULES = 64`).
3. **Future Oasis32 stdlib modules:** Naming convention for single-word Oasis32 modules once core `itty` is working (e.g., `"file"`, `"video"`, `"fb"`, `"input"`, `"time"`, `"dos"` vs. `"oasis_dos"`, `"oasis_file"`, etc.).
