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

## MODULAR_VM_BINDINGS: External `vm_stub` & PIC `.imod` Native Modules

Eliminate unconditional linking of all native extension modules into `itty_vm_stub` and remove the `.incbin` copy of `vm_stub` from `ittyc` so adding new native modules (`draw`, `rng`, etc.) does not bloat `ittyc` or unrelated user executables. Complete before adding `draw`, `rng`, or `NATIVE_FIXED_POINT`.

### Architecture
- **External `vm_stub`:** Install `itty_vm_stub` at `/lib/itty/vm_stub.bin` (via `itty_installer`) and have `ittyc` read it from OasisFS instead of embedding it via `.incbin`.
- **Zero-relocation PIC `.imod` modules:** Each optional native module compiles to a base-0, zero-`.bss`, PC-relative (`-mno-relax -Wl,--no-relax`) flat binary `/lib/itty/<name>.imod`:
  - Header (20 B + `fn_offs`): magic `"IMOD"` (4 B, `0x444F4D49`), `mod_id` (u16, `1..255`), `fn_count` (u16), `total_size` (u32, 16-byte aligned), `init_off` (u32, relative to `mod_base` or 0), `state_size` (u32, pre-heap zeroed state bytes carved by `vm_stub` or 0), followed by `fn_offs[fn_count]` (u32 offsets relative to `mod_base`).
  - **VM callbacks via `vm_api` table:** Store `VM_OFF_API_TABLE` (`0xA8`) and `VM_OFF_MOD_TABLE` (`0xAC`) in the existing 8 B padding before `VM_OFF_ROOTS_BASE` (`0xB0`, preserving `0x6C..0x6F` for `NATIVE_FIXED_POINT` and `VM_CTX_SIZE = 0x1C0`). `vm_api` exposes the 9 VM helpers modules need (`itty_str_new`, `itty_str_reserve`, `itty_vec_new`, `itty_vec_push`, `itty_vec_clear`, `itty_map_new`, `itty_map_set_raw_str`, `itty_gc_collect`, `itty_vm_mod_state`). Hardware/OS access already uses `ecall`. Zero ELF relocations required.
  - **Per-module state:** Stateless (`state_size = 0`) where possible, or carved automatically from the pre-heap arena (`align16(state_size)` zeroed bytes) and passed to `init_off(vm, state_ptr)` and indexed via `mod_table`.
- **Bundled standalone `OAEX` output:** Compiler records an imported extension-module list (`ITBC_HDR_OFF_NUM_EXT_MODS` + `ITBC_HDR_OFF_EXT_MODS_OFF` -> `u8 mod_ids[]`, `ITBC_HDR_SIZE = 0x40`) in the `ITBC` header; `ittyc` concatenates `[OAEX hdr][vm_stub.bin][ITBC][pad16][mod0.imod][mod1.imod]...` (self-describing via each `.imod`'s `total_size`) so compiled programs remain standalone with no runtime `/lib/itty/` dependency and give all unbundled RAM straight to the Cheney GC heap.
- **2D `(mod_id, fn_idx)` dispatch & lifting the 256-builtin limit:** Currently `OP_CONST_BUILTIN u8` caps total builtins at 256 (already past ~160), even though `VAL_BUILTIN` (`(id << 8) | 0x15`) has 24 bits of ID space. Keep `OP_CONST_BUILTIN u8` (`mod_id = 0`) for core `std`/`opfuncs`, and add a 3-byte `OP_CONST_EXT u8 mod_id, u8 fn_idx` (`mod_id` in `1..255`, `fn_idx` in `0..255` — up to 255 extension modules × 256 functions = 65,280 builtins), encoded in `VAL_BUILTIN` as `(((mod_id << 8) | fn_idx) << 8) | 0x15`. At startup, `vm_stub` scans the bundled `.imod` directory to map each bundled `mod_id` to its base address and runs `init_off(vm)` if non-zero; `call_ext` resolves `base` and tail-calls `base + fn_offs[fn_idx]` via `jr` (no `ecall` overhead).

### Tasks
- [x] **Externalize `vm_stub` from `ittyc`:** Remove `.incbin` from `ittyc.S`, package `/lib/itty/vm_stub.bin` in `itty_installer`, and have `ittyc` read it from OasisFS; verify `ittyc` compiles and runs existing programs and shrinks in size.
- [x] **Specify `.imod` format, `OP_CONST_EXT`, `vm_api` table, and CMake build rule:** Define header/directory constants and `OP_CONST_EXT` in `itty_bc.h`/`itty_val.h`/`itty_vm.h`, add `VM_OFF_API_TABLE` and per-module base/state mapping, and add a CMake helper (`itty_add_imod`) that builds base-0 PIC `.imod` binaries with zero `.bss` and verifies zero relocations.
- [x] **Implement `.imod` bundling in `ittyc` and dispatch in `itty_vm_stub`:** Emit `OP_CONST_EXT` and the imported `u8 mod_ids[]` list in `ITBC`, bundle only imported `/lib/itty/<name>.imod` files in `ittyc`, load/init them in `vm_stub`, and switch `call_ext` to `(mod_id, fn_idx)` dispatch; add unit tests in `ittytest` (including missing/invalid `.imod` handling).
- [x] **Migrate existing native bindings to `.imod`:** Convert `video`, `input`, `misc` (`audio`/`led`/`sys`/`serial`), `dos`, `file`, and `time` to `.imod` modules installed under `/lib/itty/`; verify full conformance suite (`ittytest`, `dos.ittytest`, `hw.ittytest`, `video.ittytest`) and confirm compiled scripts only bundle imported modules.
- [x] **Update documentation:** Document `/lib/itty/` layout, `.imod` binary format, and `vm_api` contract in `oasis32/README.md` and `oasis32/helpfiles/ittyc.txt`.

---

## DRAW_MODULE: 2D Framebuffer Drawing Primitives (`imp "draw";`)

Oasis32-specific native `.imod` module drawing directly into `FRAMEBUF` (Layer 1, 640x480 1bpp). Thin wrapper over `Oasis32`'s `lib/draw` (`oasis32_draw`, see `Oasis32/TASKS.md` → `DRAW_LIBRARY`) passing `VIDEO_FRAMEBUF_BASE` and `VIDEO_FONT_RAM_BASE`. Depends on `MODULAR_VM_BINDINGS` and `Oasis32` `DRAW_LIBRARY`.

### Agreed Design
- **Flat `int` arguments & static `.rodata` `draw_ctx`:** Itty `OP_CALL` passes args on `vstack` (no 8-register limit), so primitives take flat `int` coordinates with zero heap allocation; `draw.imod` passes a static 8-byte `.rodata` `draw_ctx` (`{ VIDEO_FRAMEBUF_BASE, VIDEO_FONT_RAM_BASE }`) to `oasis32_draw`.
- **Screen-aligned 8x8 glyph patterns:** `pattern_glyph` in `0..255` (else `ERR_DOMAIN`) tiles the corresponding 8x8 glyph from `FONT_RAM` across screen coordinates (`0x00` clears, `0xDB` fills white, `0xB0..0xB2` dither, custom `font_write` glyphs work automatically), opaque-overwriting pixels.
- **Coordinate bounds, clipping & errors:** All `x`/`y` coordinates must be in `[COORD_MIN, COORD_MAX]` (`-16384..16383`, else `ERR_DOMAIN`) and clip silently to `[0..639] x [0..479]`. `w`/`h` in `0..COORD_MAX`, `width` in `1..COORD_MAX`, `pattern_glyph` in `0..255` (else `ERR_DOMAIN`); wrong arity $\rightarrow$ `ERR_CALL`; invalid types $\rightarrow$ `ERR_TYPE`.
- **Constants:** Export `COORD_MIN` (`-16384`), `COORD_MAX` (`16383`), and pattern shortcuts `PAT_BLACK` (`0x00`), `PAT_WHITE` (`0xDB`), `PAT_DITHER25` (`0xB0`), `PAT_DITHER50` (`0xB1`), `PAT_DITHER75` (`0xB2`) (`WIDTH`/`HEIGHT` live in `video`, full glyph table in `cp437`).
- **API (v1; `hline` kept internal):**
  - `pixel(x, y, on) -> null` — set/clear single pixel (`on` is bool); clips silently.
  - `get_pixel(x, y) -> bool` — returns `true` if set, `false` if clear or out of bounds.
  - `line(x1, y1, x2, y2, width, pattern_glyph) -> null` — `width == 1` thin Bresenham; `width > 1` perpendicular quad via `trifill` (or centered `width x width` square if `x1 == x2 && y1 == y2`).
  - `rectfill(x, y, w, h, pattern_glyph) -> null` — filled rectangle at `(x, y)` of size `w x h` (`w == 0` or `h == 0` is a no-op).
  - `trifill(x1, y1, x2, y2, x3, y3, pattern_glyph) -> null` — scanline-filled triangle with exact integer top-left fill rule.

### Tasks
- [x] **Spec & docs:** Finalize `draw` API details and write `oasis32/helpfiles/itty-draw.txt` (and add to `helpfiles/itty.txt`).
- [x] **`.imod` wrapper & packaging:** Implement thin `/lib/itty/draw.imod` binding over `oasis32_draw` (argument validation + `VIDEO_FRAMEBUF_BASE`/`VIDEO_FONT_RAM_BASE` forwarding), register module dispatch, and include in `itty_installer`.
- [x] **Conformance & hardware verification:** Add `oasis32/ittytests/draw.ittytest` (verifying pixels via `get_pixel` / `fb_read_rect` for clipping, patterns, edge cases, and errors) and verify visually on hardware.

---

## RAND_MODULE: Portable Pseudorandom Number Generator (`imp "rand";`)

Portable PRNG module (Python reference interpreter + Oasis32 `/lib/itty/rand.imod` wrapping `Oasis32/lib/rand` (`oasis32_rand`), see `Oasis32/TASKS.md` → `RAND_LIBRARY`). Depends on `MODULAR_VM_BINDINGS` and `Oasis32` `RAND_LIBRARY`.

### Agreed Design
- **Shared state representation (zero conversion, zero per-draw allocation):** `rand.new(seed)` returns a 16-byte Itty `str` storing the 4 little-endian `uint32_t` words of `xoshiro128++` state (seeded via `SplitMix32`). Because an Itty `RawBuf` payload starts at `raw_ptr + 4` (4-byte aligned), `rand.imod` validates `isstr(r)`, `slen(r) == 16`, and non-zero state (else `ERR_TYPE`/`ERR_DOMAIN`), then passes the `RawBuf` pointer straight to `oasis32_rand`. On Python, the same 16-byte `bytearray` produces bit-for-bit identical sequences and serialized states.
- **API:**
  - `rand.new(seed)` — returns a new 16-byte `str` RNG state seeded from `int` (`seed & 0xFFFFFFFF` 32-bit two's complement) via `SplitMix32`.
  - `rand.entropy()` — returns a non-deterministic 30-bit `int` seed (raw boot-relative `BIOS_TIME_US` on Oasis32, not startup-anchored `time.us()`; `os.urandom` on Python).
  - `rand.next(r)` — advances `r` and returns the top 30 bits (`u32 >> 2`, `0..1,073,741,823`).
  - `rand.next_signed(r)` — advances `r` and returns the top 31 bits as a signed 31-bit `int` (`int32(u32) >> 1`, `-1,073,741,824..1,073,741,823`).
  - `rand.range(r, lo, hi)` — unbiased integer in half-open `[lo, hi)` (`lo >= hi` $\rightarrow$ `ERR_DOMAIN`).
  - `rand.bool(r)` — advances `r` and returns `(u32 >> 31) != 0` (`true` or `false`).
  - `rand.pick(r, v)` — returns `v[range(r, 0, vlen(v))]` (`ERR_DOMAIN` if `v` is empty).
  - `rand.shuffle(r, v)` — in-place downward Fisher-Yates shuffle (`i = n - 1` down to `1`, `j = range(r, 0, i + 1)`) on `vec` `v` (no-op without advancing `r` if `n <= 1`); returns `null`.

### Tasks
- [x] **Spec & docs:** Write `helpfiles/itty-rand.txt` and add `help itty-rand` to `helpfiles/itty.txt`.
- [x] **Compliance tests:** Add `ittytests/rand.ittytest` covering bit-exact reference vectors, serialized 16-byte state round-tripping, `range`/`bool`/`pick`/`shuffle`, and error cases (wrong type, bad state length, all-zero state, `lo >= hi`, empty `pick`).
- [x] **Python reference implementation:** Implement `rand` in `itty/python` using the exact 16-byte little-endian `xoshiro128++` / `SplitMix32` layout and verify compliance tests pass.
- [x] **Oasis32 `.imod` wrapper:** Build `/lib/itty/rand.imod` over `oasis32_rand` + `BIOS_TIME_US`, wire into `itty_installer`, and verify compliance tests pass on hardware.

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
