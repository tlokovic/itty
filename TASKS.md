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

## CLEANUPS: Drift, Hygiene & Minor Polish

*(None currently.)*
