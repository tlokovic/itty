# Itty In-Flight Task Tracking

This document tracks ongoing and upcoming implementation tasks, bugs, and cleanups for `itty` (primarily the bare-metal Oasis32 RV32IMAC compiler, VM, and conformance test runner under `oasis32/`).

Our guiding priorities for the Oasis32 target are Reliability/Testability first, RAM code size a close second, runtime speed third, and code reuse a distant fourth.

**Completed-item hygiene:** Keep `[x]` items only while actively working on related subsystems or when they provide useful ramp-up context for upcoming tasks. Prune them once they stop adding orientation value.

*(For the Oasis32 architecture, value representation, bytecode ISA, and GC design, see `oasis32/README.md`; for the language specification, see `README.md`.)*

### Conventions for Future Modules & Bindings
- **Unprefixed on-system names & help index:** Oasis32-specific modules do not use an `oasis32-` prefix in module import names (`"dos"`, `"video"`, `"input"`, etc.) or helpfile names (`itty-dos.txt`, `itty-video.txt`, etc.)—they are already scoped under `itty/oasis32/`. Add each new module's helpfile to `TOPICS` and `See also` in `helpfiles/itty.txt` (labeling Oasis32-specific ones clearly).
- **Zero-allocation hot paths:** Polling and I/O APIs should accept caller-owned reusable buffers/containers (`str`, `vec`, `map`) and/or batch-drain forms to avoid per-call GC churn.
- **Pure `itty_core` seam (`host_ops->call_ext`):** Keep `itty_core` free of BIOS/DOS/OAFS/VRAM dependencies; place bindings in `oasis32/bindings/` with zero `.bss` (so `itty_vm_stub` remains `.bss`-free for appended `"ITBC"`), and export module constants via compile-time tables in `itty_comp_tbl.S`.
- **Standard workflow:** Align on API & spec in `helpfiles/` / `oasis32/helpfiles/` → conformance tests in `ittytests/*.ittytest` / `oasis32/ittytests/*.ittytest` → Python reference implementation (for portable features) → Oasis32 RV32 asm + hardware verification.

---

## BUGS: Known & Latent Bugs

*(None currently.)*

---

## FUTURE_PERFORMANCE: Deferred Oasis32 Optimizations

*(Wait until real workloads justify the added code size/complexity.)*

- [ ] **Inline hot arithmetic & comparison opcodes in `itty_vm.S`:** Dedicated inline opcodes for `+`, `-`, `<`, `<=`, `==`, `!=` to avoid `OP_BINOP` → `itty_call_builtin` prologue/jump-table/arity overhead (~150–200 B `.text`; ~3–5× throughput on compute-bound loops).
- [ ] **Non-escaping function call frames (`vstack` locals):** Functions with no inner `fun` expressions (`num_fns_after == num_fns_before`) currently still allocate a heap `Env` per `OP_CALL`; storing their locals on `vstack` would eliminate GC churn when calling small leaf helpers inside tight loops.
- [ ] **Avoid temporary `Str` allocations for non-escaping string literals:** `OP_CONST_STR` allocates a fresh mutable `Str` + `RawBuf` on every evaluation (e.g. `s == "end"` in a tight loop); `m.key` already avoids this via `OP_GET_FIELD`/`OP_SET_FIELD`.
- [ ] **Streaming `.ittytest` reader in `itty_conformance.S`:** Currently buffers each `.ittytest` file in a 32 KB `.bss` array; switch to streaming `@TEST`-by-`@TEST` if any single suite approaches 32 KB.

---

## NATIVE_FIXED_POINT: Unboxed Precision-Tagged Fixed Point

Optional future feature adding native, zero-allocation fixed-point values to Itty (both Python reference and Oasis32 VM) via a portable `fixp` module (`imp fixp "fixp";`).

### Agreed Design
- **Unboxed 32-bit representation (zero GC overhead):** Uses the unused `001` tag in `oasis32/core/include/itty_val.h`:
  - `[31:4]`: 28-bit signed two's-complement payload (`val << 4`, raw range `-134,217,728 .. 134,217,727`)
  - `[3]`: 1-bit precision slot selector (`0` or `1`)
  - `[2:0]`: `001` (`fixp` tag)
- **Two lazily assigned precision slots (`P` in `1..27`):**
  - Stored as two 1-byte entries (`0 = unassigned`) in the existing unused 4-byte padding at `VmCtx` offset `0x6C..0x6F` (0 extra bytes in `VmCtx`).
  - Constructors/rescalers (`fixp.from_int(n, P)`, etc.) lazily bind `P` to slot 0 or slot 1 on first use and fail if a 3rd distinct `P` is requested. Callers manage the 2-slot budget and pass `P` into reusable modules.
- **Strict per-precision type semantics:**
  - `fixp<P0>`, `fixp<P1>`, and `int` are distinct types for native operators and maps:
    - `+`, `-`, `*`, `/`, unary `-`, `<`, `<=`, `>`, `>=` require matching precision slots (else `ERR_TYPE`); overflow or div-by-zero traps with `ERR_DOMAIN`.
    - `==` / `!=` compares raw 32-bit tagged words (so different precisions and `int` are never equal).
    - Map keys hash the raw 32-bit tagged word directly (matching `==` with no normalization needed).
  - Same-precision `+`, `-`, unary `-`, and comparisons operate directly on the tagged words without reading the slot table; `*` uses 64-bit `mul`/`mulh` + right shift by `P`; `/` shifts left by `P` into 64-bit + signed divide.
- **Explicit conversions & cross-precision ops in `fixp` module:** Explicit conversion to/from `int`, rescaling between precisions, formatting, and explicit cross-precision / `int` comparison helpers (`fixp.eq`, `fixp.gt`, etc.) live in the `fixp` module.

### Tasks
- [ ] Update language spec
- [ ] Design `fixp` module
- [ ] Implement compiler and VM support
- [ ] Implement `fixp` module
- [ ] Test
- [ ] Update other docs

---

## CLEANUPS: Drift, Hygiene & Minor Polish

*(None currently.)*
