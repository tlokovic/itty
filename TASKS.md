# Itty In-Flight Task Tracking

This document tracks ongoing and upcoming implementation tasks, bugs, and cleanups for `itty` (primarily the bare-metal Oasis32 RV32IMAC compiler, VM, and conformance test runner under `oasis32/`).

Our guiding priorities for the Oasis32 target are Reliability/Testability first, RAM code size a close second, runtime speed third, and code reuse a distant fourth.

**Completed-item hygiene:** Keep `[x]` items only while actively working on related subsystems or when they provide useful ramp-up context for upcoming tasks. Prune them once they stop adding orientation value.

*(For the Oasis32 architecture, value representation, bytecode ISA, and GC design, see `oasis32/README.md`; for the language specification, see `README.md`.)*

---

## BUGS: Known & Latent Bugs

*(None currently.)*

---

## FEATURES: Oasis32 Compiler & VM Roadmap

### Stage 1 — Value Representation, Cheney GC & Pure `val` Arithmetic (`oasis32/core/`)
- [x] **Add DOS test-harness sink (`oasis32/ittytest/test_sink_dos.S`):** Implement `oasis32_test_harness`'s link-time sink (`test_sink_puts` via `DOS_CONSOLE_PUTS`, no-op `test_sink_set_led`, clean `a0 = 1` unwind to DOS on `test_sink_fail_exit`) so `ittytest` can use `TEST_ASSERT_EQ`, `TEST_CALL`, and `TEST_GUARDED_BUF`.
- [x] **Define value-tag, header & error-code constants (`itty_val.h`):** Pure `#define` header (usable in `.S`) for 3-bit low tags (`xx0` 31-bit signed fixnum, `011` Heap Object, `101` Immediate, `111` GC forwarding), immediates (`VAL_UNINIT`, `VAL_EMPTY_BUF`, `VAL_BUILTIN`), Heap Object headers (`bit 7 = 1`, `bit 6 = P` raw-vs-traced, subtypes `RawBuf`, `Str`, `Vec`, `ValBuf`, `Closure`, `Env`), `itty_gc_ctx` layout, and `ERR_LOAD` (`1`) .. `ERR_RESOURCE` (`8`).
- [x] **Implement Cheney semi-space GC (`itty_gc.S`):** Pure `(a0 = result, a1 = err)` convention over a caller-allocated `itty_gc_ctx` (zero global state).
  - `itty_gc_init(ctx, heap_base, heap_size)` splitting the arena into two 8-byte-aligned semi-spaces (`from-space` / `to-space`).
  - `itty_alloc_obj(ctx, header_word, aligned_size)` bump allocator triggering `itty_gc_collect` on exhaustion, zero-filling payloads, and returning clean `ERR_RESOURCE` OOM if still insufficient.
  - `itty_gc_collect(ctx)` evacuating internal scratch roots, fixed root block, active value stack, and active call-stack `saved_env` words, then running O(1)-stack linear `scan` over `to-space` (`P = 0` raw skip vs. `P = 1` traced words) and swapping semi-spaces.
  - Resizable `Str` (`RawBuf`) and `Vec` (`ValBuf`) helpers (`itty_str_new`, `itty_str_push`, `itty_str_pop`, `itty_vec_new`, `itty_vec_push`, `itty_vec_pop`) preserving reference identity across growth and clearing vacated `vpop` slots.
- [x] **Implement pure 31-bit tagged arithmetic (`itty_arith.S`):** Pure `(a0 = result, a1 = err)` convention on tagged fixnums.
  - Overflow-checked 31-bit `add`, `sub`, `neg`, `mul`, `div`, `mod`, and 64-bit-intermediate `muldiv` (returning `ERR_DOMAIN` on overflow or div/mod by zero).
  - Range-checked 31-bit shifts (`shl`, `shr_s`, `shr_u` for `0..30`).
- [x] **Wire Stage 1 RAM unit tests into `ittytest` (`itty_gc_test.S`, `itty_arith_test.S`):**
  - GC tests: allocation alignment, unreachable reclamation, root rewriting, shared DAG `eq` identity, cyclic vectors (`vpush(v, v)`), `spush`/`vpush` growth across GC, repeated semi-space flips, and clean OOM on tiny heaps.
  - Arithmetic tests: `INT31_MIN` (`-1073741824`) / `INT31_MAX` (`1073741823`) boundaries, overflow detection, truncation-toward-zero `div`/`mod`, 64-bit `muldiv` corner cases, and `0..30` shift bounds.

### Stage 2a — Bytecode Spec Header & Pull-Based CP437 Lexer (`oasis32/core/`)
- [x] **Define bytecode image (`"ITBC"`), opcode, builtin-ID & token constants (`itty_bc.h`):** Pure `#define` header for the offset-based `"ITBC"` binary blob (`ModMeta`, `FnMeta`, `StrMeta`), 1–3 B byte-stream opcodes, `sys`/`val` builtin IDs, token kinds, `itty_lex_ctx`, and `itty_tok`.
- [x] **Implement pull-based CP437 lexer (`itty_lex.S`):** `itty_lex_init` / `itty_lex_next` (zero token-array allocation; caller-provided string decode buffer) handling whitespace, `//` comments, printable-ASCII guard, 7 keywords vs. IDs, overflow-safe 31-bit decimal literals (returning tagged fixnums), string escapes (`\" \\ \n \r \t \b \xHH` incl. `\x00`), `(line, col)` tracking, and `ERR_LEX` / `ERR_RESOURCE`.
- [x] **Add Stage 2a lexer unit tests in `ittytest` (`itty_lex_test.S`):** All token kinds, keyword-prefix IDs, string escapes & raw CP437 bytes, 31-bit literal edge values & overflows, `(line, col)` tracking, and all `ERR_LEX` / buffer-overflow error modes.

### Stage 2b — Module Loader, Parser & Phase 2 Static Resolver (`oasis32/core/`)
- [x] **DFS module graph loader (`itty_load.S` / `itty_compile.S`):** `lib/path:path_resolve` canonicalization, `VISITING`/`VISITED` cycle detection (`ERR_LOAD`), NUL-byte path rejection, `"sys"`/`"val"` stdlib dispatch, post-order module list.
- [x] **Recursive-descent parser & compact byte-stream emitter (`itty_parse.S`):** 1-token lookahead over `itty_lex_next`, bounded `parse_depth` (`ERR_RESOURCE`), scope tree, hoisted `var` tracking, 1–3 B bytecode emission, fixed 3-byte placeholder slots for unresolved identifiers, `FnMeta` & constant pool.
- [x] **Phase 2 static resolver & `"ITBC"` serializer (`itty_compile.S`, `itty_comp_tbl.S`):** Duplicate decl/param & module-vs-import collision checks (`ERR_NAME`), `_` privacy filtering, prefixing, first-import-wins, top-level `ret` check (`ERR_CALL`), in-place fixup patching, final `"ITBC"` blob output.
- [x] **Add Stage 2b compiler unit tests in `ittytest` (`itty_compile_test.S`):** Syntax errors, cycle detection, `lib/path` normalization, hoisted shadowing, collision/read-only `ERR_NAME`, top-level `ret` `ERR_CALL`, and `"ITBC"` output verification.

### Stage 3 — Bytecode VM & `val`/`sys` Standard Library (`oasis32/core/`)
- [x] **Iterative bytecode VM (`itty_vm.S`):** Byte-stream fetch/decode loop, `vstack`/`cstack` bounds checks (`ERR_RESOURCE`), GC-safe `OP_CALL`/`OP_RET`, `itty_vm_unwind` unwinding, periodic `host_ops->yield` hook.
- [x] **`val` & `sys` stdlib modules (`itty_stdlib.S`):** All 44 `val` and `sys` operations (`eq`/`ne`/`is*`, eager `and`/`or`/`not`, arithmetic/bitwise, `str*`, `vec*`, `scat`, `fmt`, `argv`, `exit`, `print`) + end-to-end VM unit tests (`itty_vm_test.S`).

### Stage 4 — Conformance Suite Runner (`oasis32/ittytest/`)
- [x] **Implement `itty_tests.txt` runner in `ittytest` (`itty_conformance.S`):** Read test file from OasisFS via `lib/oafs`, parse `@TEST`/`@ARGS`/`@FILE`/`@EXPECT_RC`/`@EXPECT_OUTPUT`/`@END_TEST` blocks, execute `itty_compile` → `itty_vm_run` over an in-RAM mock VFS + raw stdout capture buffer, and verify all 119 conformance tests pass on Oasis32.

### Stage 5 — `ittyc` Compiler & `itty_vm.stub` `OAEX` Packaging (`oasis32/ittyc/`, `oasis32/vm_stub/`)
- [x] **Build `itty_vm_stub` (`vm_stub/itty_vm_stub.S`):** Pre-linked `OAEX` runtime stub (5,988 B `.text`, 288 B `.rodata`, 0 B `.bss`, 395,132 B slack) with dynamic VM context/stack/heap carving right after the appended `"ITBC"` blob.
- [x] **Complete `ittyc` DOS executable (`ittyc/ittyc.S`):** Embeds `itty_vm_stub.oasis32-exe` via `.incbin`, supports `ittyc <src.ity> [output_exe]` (auto-stripping `.ity`), compiles via `oafs`, stamps `payload_sz` + chained IEEE 802.3 `crc32` into the 32-byte `OAEX` header, and writes a standalone DOS executable to OasisFS.

### Language Evolution — Unified Dot Notation (Pseudo-Structs & Module Namespaces)

**Agreed Semantics:**
- **Dot operator (`.`):** Postfix operator at Precedence 8 (same level as `(...)` and `[...]`, left-associative). Right-hand operand is `id` (keywords disallowed). Supports chaining (`a.b.c`, `a[0].b`, `obj.fn(x)`, `foo.cfg.port = 8080;`).
- **Map pseudo-structs:** When the LHS is not a static module namespace, `a.b` reads string key `"b"` from map `a` (`ERR_TYPE` if `a` is not a map, `ERR_DOMAIN` if missing) and `a.b = rhs;` inserts/overwrites `"b"` in map `a` (left-to-right evaluation; unparenthesized LHS required, so `(a.b) = 1;` is `ERR_SYNTAX`). No implicit `this`/`self`.
- **Module namespaces (replaces import prefixing):**
  - `imp "foo.ity";` unchanged (imports public symbols into module scope).
  - `imp foo "foo.ity";` introduces a single static namespace alias `foo` at module scope; public symbols are accessed via `foo.sym` (resolved statically at compile time — no heap module objects, no upgrading).
  - Parentheses: `(foo).bar` and bare `foo` in any value context produce `ERR_NAME`; `(foo.bar)` is valid (parenthesizes the resolved value).
  - Read-only enforcement: `foo.bar = rhs;` produces `ERR_NAME`, while mutating a container held in `foo.bar` (e.g. `foo.bar.baz = 1;`, `foo.bar[0] = 1;`) remains valid. `foo._priv` produces `ERR_NAME`.
  - Collisions & shadowing: duplicate aliases (`imp foo "a"; imp foo "b";`), module-level `var foo`, or collision between alias `foo` and an unqualified import exporting `foo` all produce `ERR_NAME`. Nested scopes (`fun` params, `var` in `fun`/`if`/`while`, including hoisted `var`) may shadow a module alias, turning `foo.bar` in that scope into a normal map field access.

**Implementation Steps:**
- [x] **Update language specification (`helpfiles/`):**
  - `helpfiles/itty-grammar.txt`: add `dot = "." ;` token, `dot id` to `postfix_expr`, and `dotassignstmt = postfix_expr dot id equal expr semi ;` to `stmt`.
  - `helpfiles/itty-lang.txt`: document `.` precedence, map pseudo-struct read/write semantics, and module namespace imports (replacing prefixing), including collision, shadowing, and parenthesization rules.
  - `helpfiles/itty.txt`: update example import to namespace alias syntax and update `ERR_NAME`/`ERR_TYPE`/`ERR_DOMAIN` descriptions for dot access and module namespaces.
- [x] **Update conformance test suite (`itty_tests.txt`):**
  - Migrate existing prefix-import tests to module namespace dot syntax.
  - Add tests covering map dot read/write/chaining, `ERR_TYPE`/`ERR_DOMAIN`/`ERR_SYNTAX` (including `(a.b) = 1;` and keyword fields), module dot access, `(mod.x)` valid vs `(mod).x` / bare `mod` `ERR_NAME`, `mod.x = 1;` `ERR_NAME`, `mod.map.k = 1;` valid, `mod._priv` `ERR_NAME`, alias collisions, and nested-scope shadowing (including hoisted `var`).
- [x] **Update Python reference implementation (`python/itty.py`):**
  - Lex `.`, parse `DotExpr` and `DotAssignStmt`, update Phase 2 name resolution for static module namespaces vs. map field access, and verify `python python/itty_test.py` passes 100%.
- [x] **Update Oasis32 compiler, VM & docs (`oasis32/`):**
  - `itty_bc.h`: add `TOK_DOT`, `OP_GET_FIELD u16` (3 B), and `OP_SET_FIELD u16` (3 B).
  - `itty_lex.S`: lex `.` token.
  - `itty_map.S`: add raw `(ptr, len)` key lookup/update helpers so field reads and overwrites avoid allocating temporary `Str` objects (only allocating a `Str` key on new-key insert).
  - `itty_vm.S`: implement `OP_GET_FIELD` and `OP_SET_FIELD` against constant-pool strings.
  - `itty_parse.S` & `itty_compile.S`: parse `.id` postfix and dot-assignment; emit `OP_GET_FIELD`/`OP_SET_FIELD` for map access; resolve static module namespaces in Phase 2 (including 6-byte patchable `[3B fixup][3B OP_GET_FIELD]` for potentially-shadowed aliases in nested scopes); enforce alias collision and read-only rules.
  - Update unit tests (`itty_lex_test.S`, `itty_compile_test.S`, `itty_vm_test.S`) and `oasis32/README.md`, then confirm `ittytest` passes 100% of `itty_tests.txt`.

### Language Evolution — Standard Library Cleanup & Consolidation

**Agreed Design:**
- Replace the `sys` and `val` standard modules with two modules: **`std`** (everyday core library) and **`opfuncs`** (functional/variadic counterparts of language operators).
- Split polymorphic `mget` into strictly 2-arg `mget(m, k)` in `opfuncs` (matching `m[k]`) and strictly 3-arg `mgetdef(m, k, def)` in `std` (making every non-variadic builtin strictly fixed-arity).
- **`std` (32 functions):**
  - Process / I/O (3): `argv`, `exit`, `print`
  - Predicates (5): `isint`, `isstr`, `isvec`, `ismap`, `isfun`
  - Math / Bitwise (8): `muldiv`, `band`, `bor`, `bxor`, `bnot`, `shl`, `shr_s`, `shr_u`
  - Strings (6): `str`, `slen`, `spush`, `spop`, `scat`, `fmt`
  - Vectors (4): `vec`, `vlen`, `vpush`, `vpop`
  - Maps (6): `map`, `mlen`, `mhas`, `mgetdef`, `mdel`, `mkeys`
- **`opfuncs` (21 functions):**
  - Equality (2): `eq`, `ne`
  - Boolean (3): `and`, `or`, `not`
  - Arithmetic (6): `add`, `sub`, `mul`, `div`, `mod`, `neg`
  - Comparisons (4): `lt`, `le`, `gt`, `ge`
  - Indexing (6): `sget`, `sset`, `vget`, `vset`, `mget` (2-arg only), `mset`

**Implementation Steps:**
- [x] **Update language specification (`helpfiles/` and `README.md`):**
  - `helpfiles/itty-stdlib.txt`: reorganize into `std` (32) and `opfuncs` (21), replacing `sys`/`val` and documenting 3-arg `mgetdef` vs. 2-arg `mget`.
  - `helpfiles/itty.txt`, `helpfiles/itty-lang.txt`, `README.md`: update `imp "sys";` / `imp "val";` references and examples to `imp "std";` (and `opfuncs` where applicable) and update `mget` / `mgetdef` references.
- [x] **Update conformance test suite (`itty_tests.txt`):**
  - Migrate existing `imp "sys";` / `imp "val";` imports to `imp "std";` (and `imp "opfuncs";` in tests exercising functional operator forms).
  - Update `mget` 3-arg calls to `mgetdef`, add arity tests for 2-arg `mget` and 3-arg `mgetdef`, and verify `imp "sys";` / `imp "val";` are no longer stdlib modules (`ERR_LOAD`).
- [x] **Update Python reference implementation (`python/itty.py`):**
  - Replace `build_sys_module` / `build_val_module` with `build_std_module` and `build_opfuncs_module`, split `fn_mget` (2-arg) and `fn_mgetdef` (3-arg), update stdlib dispatch, and verify `python python/itty_test.py` passes 100%.
- [x] **Update Oasis32 compiler, VM & docs (`oasis32/`):**
  - `itty_bc.h` & `itty_comp.h`: add `ITTY_BI_MGETDEF`, replace `IMP_KIND_SYS`/`IMP_KIND_VAL` with `IMP_KIND_STD`/`IMP_KIND_OPFUNCS`.
  - `itty_compile.S` & `itty_comp_tbl.S`: dispatch `"std"` and `"opfuncs"` in `_load_module` and update `comp_lookup_stdlib` tables.
  - `itty_stdlib.S`: split `ITTY_BI_MGET` (strictly 2-arg) and `ITTY_BI_MGETDEF` (strictly 3-arg).
  - Update unit tests (`itty_compile_test.S`, `itty_vm_test.S`) and `oasis32/README.md`, build, and confirm `ittytest` passes 100% of `itty_tests.txt` on Oasis32.

### Language Evolution — Diagnostics: `file:line` & Runtime Backtraces (`oasis32/`)

**Agreed Design:**
- **`"ITBC"` format (`itty_bc.h`):**
  - Extend header from 48 B (`0x30`) to 56 B (`0x38`) with `LINES_OFF` (`0x30`) and `LINES_LEN` (`0x34`).
  - Extend `ModMeta` from 8 B to 16 B: `{ entry_ip, code_end_ip, var_count, path_cstr_off }`. Because each module's bytecode (including its nested `fun` bodies) is emitted contiguously during `comp_parse_module`, `[entry_ip, code_end_ip)` uniquely identifies the owning module and its NUL-terminated path (stored in `str_data`) for any runtime `ip`—no module IDs needed in the line table.
- **Compact 2-byte delta line table (~1.75 KB for a 1,000-line program, ~0.45% of TPA):**
  - Normal record (2 B): `(dip_u8, dline_u8)` with `dip in 0..254`, `dline in 1..254` → `ip += dip; line += dline`.
  - Escape/reset record (5 B): `0xFF, abs_ip_u16, abs_line_u16` (used at module boundaries or when `dip >= 255`, `dline == 0`, or `dline >= 255`).
  - Lookup maps `fault_ip = (ip - code_base) - 1` (works uniformly for both the faulting instruction and every `cstack` return address `saved_ip`).
- **Error output & crash log (`/tmp/ittycrash`):**
  - Via `host_ops->write_error` when non-NULL (keeping `itty_conformance.S` unaffected).
  - Compile-time: `ERROR: <ERR_*> at <file>:<line>\n` (or `ERROR: <ERR_*>\n` if no location applies).
  - Runtime: `ERROR: <ERR_*> at <file>:<line>\n` followed by up to 16 call-stack frames (`  at <file>:<line>\n`, plus `  ... (<N> more frames)\n` if deeper).
  - **On Oasis32 (`itty_vm_stub` and `ittyc`):** In addition to printing to `DOS_CONSOLE_PUTS`, capture error text into a small crash buffer (e.g. 1 KB) and, on fatal error after unwind, best-effort ensure `/tmp` exists and write/overwrite `/tmp/ittycrash` via `oasis32_oafs` (reusing the post-unwind VM arena for `oafs_disk`/`oafs_file` so normal execution pays zero extra RAM; never masking the original exit code if the write fails).

**Implementation Steps:**
- [x] **Extend `"ITBC"` format & emit line table (`itty_bc.h`, `itty_comp.h`, `itty_parse.S`, `itty_comp_tbl.S`):**
  - Update `ITBC_HDR_*` (56 B) and `ITBC_MOD_*` (16 B, recording `code_end_ip` and `path_cstr_off` in `str_data`).
  - Carve a line-table staging buffer in compiler scratch, emit 2-byte delta / 5-byte escape records as bytecode is emitted, and serialize the line table into `"ITBC"`.
- [x] **Add runtime `file:line` lookup, backtrace printer & `/tmp/ittycrash` logging (`itty_vm.S`, `vm_stub/itty_vm_stub.S`, `itty_vm_test.S`):**
  - Add `_vm_lookup_loc(vm, ip_off) -> (path_cstr, line)` scanning `ModMeta` ranges and the delta line table.
  - On fatal runtime errors, emit `ERROR: <ERR_*> at <file>:<line>\n` and walk `cstack` top-down to print `  at <file>:<line>\n` frames (capped at 16).
  - Link `oasis32_oafs` into `itty_vm_stub` (also prepares for future `fs` module), tee `write_error` to both console and a small buffer, and flush to `/tmp/ittycrash` after unwind on non-zero `ERR_*` exit (creating `/tmp` if missing).
  - Add unit tests in `itty_vm_test.S` capturing `write_error` to assert exact `file:line` and multi-module backtrace output.
- [x] **Add compile-time `file:line` diagnostics & `/tmp/ittycrash` logging (`itty_compile.S`, `itty_parse.S`, `ittyc.S`, `itty_compile_test.S`, `oasis32/README.md`):**
  - Track source line on `CompFixup`, `CompVar`, `CompImp`, and deferred Phase 1 errors (0 B runtime cost), and emit `ERROR: <ERR_*> at <file>:<line>\n` via `host_ops->write_error` in `itty_compile`.
  - Wire `ittyc.S`'s `host_ops->write_error` to `DOS_CONSOLE_PUTS` + `/tmp/ittycrash`, update unit tests & `oasis32/README.md`, and verify `ittytest`, `ittyc`, and `/tmp/ittycrash` on Oasis32.

### Language Evolution — Ergonomics & Control Flow

*(Follow the standard 4-stage workflow per feature: align/spec in `helpfiles/` → conformance tests in `itty_tests.txt` → Python reference in `python/itty.py` → Oasis32 RV32 asm in `oasis32/` + hardware `ittytest` confirmation.)*

- [x] **Add `bool` literal & value type (`true` / `false`):**
  - New reserved keywords/literals `true` and `false` (disallowed as identifiers or field names like `m.true`; strict boolean type — no int truthiness!), `isbool(x)` in `std`, `print`/`fmt` formats as `true` / `false`.
  - **Strict semantics:** `if`, `while`, `&&`, `||`, `!`, and `opfuncs` `and`/`or`/`not` accept **only `bool`** (`ERR_TYPE` on `int` or any other type). Short-circuit `false && 1` -> `false` and `true || 1` -> `true` (unevaluated RHS not checked), while `true && 1`, `false || 1`, and eager `and(false, 1)` / `or(true, 1)` -> `ERR_TYPE`. `true == true` is `true`, `false == false` is `true`, `true == 1` / `false == 0` is `false`. `bool` is not a valid map key (`ERR_TYPE`).
  - **Return type updates:** all comparisons (`==`, `!=`, `<`, `<=`, `>`, `>=`), logical ops (`&&`, `||`, `!`, `and`, `or`, `not`), type predicates (`isint`, `isstr`, `isvec`, `ismap`, `isfun`, `isbool`), `eq`/`ne`/`lt`/`le`/`gt`/`ge`, `mhas`, and `mdel` return `bool` (`true`/`false`) instead of `0`/`1`.
  - **Oasis32 note:** encode as 0-heap-byte immediates `ITTY_VAL_FALSE` (`0x1D`) and `ITTY_VAL_TRUE` (`0x25`) in `itty_val.h`, plus `OP_CONST_FALSE` / `OP_CONST_TRUE` (1 B each). Update `OP_JMP_IF_FALSE` to check for `ITTY_VAL_FALSE` / `ITTY_VAL_TRUE` (`ERR_TYPE` otherwise), and migrate existing `if (1)` / `0`/`1` predicate tests in `itty_tests.txt` and `itty_vm_test.S`.
- [x] **Add `null` literal & value type (with implicit `ret null`):**
  - New keyword/literal `null` (7th value type), `isnull(x)` in `std` (returning `bool`), `print`/`fmt` formats as `null`, `null == null` is `true` and `null == <other>` is `false`, `if (null)` / `while (null)` / `!null` produce `ERR_TYPE` (strict `bool`-only conditions).
  - **Agreed return semantics:**
    - Falling off the end of a function implicitly returns `null` (replaces `OP_FALLOFF` `ERR_CALL` — update existing `call_err_fall_off_end` / `src_vm_falloff` tests!).
    - Bare `ret;` is allowed as shorthand for `ret null;`.
    - Side-effecting / mutating stdlib functions with no meaningful return value (`print`, `spush`, `vpush`, `sset`, `vset`, `mset`) return `null` instead of `0` (update `helpfiles/itty-stdlib.txt` and existing return-value tests like `sys_print_return_value`, `string_operations`, `vector_operations`).
  - **Oasis32 note:** encode as a 0-heap-byte immediate sentinel `ITTY_VAL_NULL` (`0x2D`, tag `101`, bit 7 = `0`) in `itty_val.h`, plus `OP_CONST_NULL` (1 B).
- [x] **Add `else if` chaining:**
  - Allow `if (c1) { ... } else if (c2) { ... } else { ... }` (arbitrary chaining; desugars to `else { if (c2) { ... } }`, keeping `{ ... }` mandatory on bodies).
  - Note: existing test `syntax_err_else_if` in `itty_tests.txt` must be replaced with valid `else if` tests (and verify `else` without `{` or `if` is still `ERR_SYNTAX`).
- [x] **Add `break` and `continue`:**
  - New keywords `break` and `continue` (`break;` / `continue;` statements inside loops).
  - **Agreed error code:** `break`/`continue` outside a loop (or across a `fun` boundary inside a loop) produces `ERR_SYNTAX` (caught statically at parse time).
  - **Oasis32 note:** must emit the right number of `OP_POP_ENV`s for any enclosing `if`/`else` block frames that have `has_env` (bit 1 of `CSCOPE_OFF_IS_FUN`) before jumping to the loop exit / loop header, and patch forward `break` jumps cleanly (compile-time loop stack in `CompCtx` scratch).
- [x] **Add unified `for (... in ...)` loop** *(depends on `bool`, `null` & `break`/`continue`)*:
  - New keywords `for`, `in`, and `by` (plus `..` token `TOK_DOTDOT` in lexer, syntax-only inside `for` header so no Range heap object is needed).
  - Four agreed forms (all give each iteration a fresh lexical scope frame for closures, and `continue` safely advances the loop):
    1. `for (i in m..M [by s]) { ... }` — half-open integer range (`s` defaults to `1`; `ERR_TYPE` if `m`/`M`/`s` not ints; `s == 0` → `ERR_DOMAIN`; `s > 0` runs while `i < M`; `s < 0` runs while `i > M`, supporting descending ranges like `10..0 by -1`; zero heap allocation).
    2. `for (x in container) { ... }` — iterates `vec` elements, `str` bytes, and `map` **values** (`ERR_TYPE` on non-container/non-fun).
    3. `for (k, v in container) { ... }` — iterates `vec`/`str` `(index, elem)` and `map` `(key, val)` directly without allocating `mkeys()`.
    4. `for (x in fn) { ... }` — calls 0-arg function/closure `fn()` each iteration, stopping when it returns `null` (single-var form only; `for (k, v in fn)` → `ERR_TYPE`).
  - **Agreed mutation semantics:** in-place value updates (`v[i] = x`, `s[i] = b`, overwriting an existing map key `m[k] = x`) are safe; structural mutations (`vpush`/`vpop`/`spush`/`spop`, inserting/deleting map keys) during `for (... in container)` have unspecified iteration behavior (may skip or revisit elements) while remaining memory-safe (check `idx < current_len` / `slot < current_cap` each step). Document `while` for resizing `vec`/`str` and `for (k in mkeys(m))` for mutating `map` keys.
- [x] **Optimize closure-free `for` loops to reuse a single `Env` frame (`oasis32/`):**
  - When a `for` loop body contains no `fun` expressions transitively (`num_fns_after == num_fns_before`), hoist `OP_PUSH_ENV` before the loop and `OP_POP_ENV` to `break_cleanup` in-place (single pass), so the loop allocates 1 `Env` instead of 1 per iteration.
  - Add 1-byte `OP_RESET_ENV` (`0x23`) to reset `cur_env` slots to `ITTY_VAL_UNINIT` at each iteration when the body declares additional `var`s (preserving hoisted-var `ERR_NAME` and GC liveness), or emit `OP_NOP` when the body only has the loop variable(s).
  - Verify with black-box conformance tests (hoisted `var` `ERR_NAME` on iteration 2, nested `break`/`continue`/0-iter, inner `fun` capturing outer loop var) and a white-box `itty_vm_test.S` assertion (`gc_count == 0` over 20,000 iterations).
- [x] **Optimize closure-free `while` loops (with body `var`s) to reuse a single `Env` frame (`oasis32/`):**
  - Add `OP_ALLOC_ENV u8` (`0x24`, 2 B: allocates `Env` parked on `vstack`, `cur_env` unchanged) and `OP_ENTER_ENV` (`0x25`, 1 B: activates parked `Env` and resets slots via `.Lop_reset_env`).
  - When a `while` body has `var_count > 0` and no `fun` expressions (`num_fns_after == num_fns_before`), patch pre-loop slot to `OP_ALLOC_ENV n`, body-start `OP_PUSH_ENV n` to `OP_ENTER_ENV, OP_NOP`, and emit `OP_POP` at `break_cleanup` (so `cond` still runs in `outer_scope` and `break`/`continue`/`ret` unwind cleanly).
  - Verify with black-box conformance tests (hoisted `var` `ERR_NAME` on iteration 2, `break`/`continue`/`ret`) and a white-box `itty_vm_test.S` assertion (`gc_count == 0` over 20,000 iterations).
- [x] **Add `assert` statement, `fail(...)` in `std`, `ERR_FAIL` (`9`), and multiline diagnostics:**
  - **New error code `9` (`ERR_FAIL`):** Used by both `assert` and `fail`.
  - **Multiline diagnostic format (compile-time & runtime):** `ERROR: ERR_<NAME>[: <msg>]\n` followed by `  at <file>:<line>\n` for the faulting site and each caller frame (omitting `: <msg>` when empty; keeps `ERROR:` clean on 80-col displays and works directly with Oasis32 `er`).
  - **`fail(...)` in `std` (0+ args, variadic):** Formats/concatenates args using `fmt`/`print` rules, emits `ERROR: ERR_FAIL[: <msg>]` + backtrace (and writes `/tmp/error`), exits with code `9`.
  - **`assert(cond[, msg1, ...]);` statement (new keyword `assert`):** Strict `bool` `cond` (`ERR_TYPE` if non-bool); on `true`, skips message expressions completely (0 allocations, 0 calls via `OP_JMP_IF_TRUE`); on `false`, evaluates message args left-to-right and invokes the `fail` path (works without `imp "std";`).

### Language Evolution — Oasis32 DOS / FS / Device Support (Queued)
- [x] **Standardize error log path to `/tmp/error` (`oasis32/vm_stub/itty_vm_stub.S`, `oasis32/ittyc/ittyc.S`, `oasis32/helpfiles/ittyc.txt`):**
  - Change both `itty_vm_stub` (runtime errors/backtraces) and `ittyc` (compile-time diagnostics) to write `/tmp/error` (`DOS_ERROR_LOG_PATH`) instead of `/tmp/ittycrash`.
  - Keep CLI usage / I/O errors in `ittyc` console-only (do not clobber `/tmp/error` when there is no `file:line`).
  - Existing `ERROR: <ERR_*> at <file>:<line>` and `  at <file>:<line>` output already conforms to the Oasis32 `er` end-of-line `at <file>:<line>` convention.
- [ ] **Design DOS console-disable interaction with `print()` & error messages:** Once `itty` programs can disable the DOS console (for graphics or custom text UIs via `DOS_SET_GUI_ENABLED`), decide how `print()` behaves while the console is disabled and ensure fatal error/crash diagnostics re-enable the DOS console (in addition to writing `/tmp/error`) before printing.

---

## FUTURE_PERFORMANCE: Deferred Oasis32 Optimizations

*(Wait until real workloads justify the added code size/complexity.)*

- [ ] **Inline hot arithmetic & comparison opcodes in `itty_vm.S`:** Dedicated inline opcodes for `+`, `-`, `<`, `<=`, `==`, `!=` to avoid `OP_BINOP` → `itty_call_builtin` prologue/jump-table/arity overhead (~150–200 B `.text`; ~3–5× throughput on compute-bound loops).
- [ ] **Non-escaping function call frames (`vstack` locals):** Functions with no inner `fun` expressions (`num_fns_after == num_fns_before`) currently still allocate a heap `Env` per `OP_CALL`; storing their locals on `vstack` would eliminate GC churn when calling small leaf helpers inside tight loops.
- [ ] **Avoid temporary `Str` allocations for non-escaping string literals:** `OP_CONST_STR` allocates a fresh mutable `Str` + `RawBuf` on every evaluation (e.g. `s == "end"` in a tight loop); `m.key` already avoids this via `OP_GET_FIELD`/`OP_SET_FIELD`.
- [ ] **Streaming `itty_tests.txt` reader in `itty_conformance.S`:** Currently buffers the whole file in a 128 KB `.bss` array (~50 KB used); switch to streaming `@TEST`-by-`@TEST` if the suite approaches 128 KB.

---

## CLEANUPS: Drift, Hygiene & Minor Polish

*(None currently.)*
