# Itty In-Flight Task Tracking

This document tracks ongoing and upcoming implementation tasks, bugs, and cleanups for `itty` (primarily the bare-metal Oasis32 RV32IMAC compiler, VM, and conformance test runner under `oasis32/`).

Our guiding priorities for the Oasis32 target are Reliability/Testability first, RAM code size a close second, runtime speed third, and code reuse a distant fourth.

**Completed-item hygiene:** Keep `[x]` items only while actively working on related subsystems or when they provide useful ramp-up context for upcoming tasks. Prune them once they stop adding orientation value.

*(For the Oasis32 architecture, value representation, bytecode ISA, and GC design, see `oasis32/README.md`; for the language specification, see `README.md`.)*

---

## BUGS: Known & Latent Bugs

*(None currently.)*

---

## OASIS32_BINDINGS: Portable & Oasis32 System Bindings

Memory-safe standard bindings for portable host/Oasis32 services and Oasis32-specific DOS/BIOS/Video subsystems. (Raw pointer/hardware hazards—`BIOS_SYS_SET_OS_ECALL_HANDLER`, raw `BIOS_BLK_DISK` sector I/O, and arbitrary memory peek/poke—are intentionally excluded.)

**Design Guideline — Zero-Allocation Hot Paths:** Binding APIs used in polling or I/O loops should avoid allocating heap objects per call by accepting caller-owned reusable buffers/containers (`str`, `vec`, `map`) and/or providing batch-drain forms, preventing GC pauses from dropping input/serial events or hitching 60 Hz frames.

*(Follow the standard workflow: align on each module's API and spec in `helpfiles/` / `oasis32/helpfiles/` → tests → Python implementation for portable modules → Oasis32 RV32 asm + hardware verification.)*

### Prerequisites (`std`)
- [ ] **Container capacity management (`sreserve`, `sclear`, `vreserve`, `vclear`):** Expose existing `Str`/`Vec` capacity (`RawBuf`/`ValBuf` `cap`) vs. active `len` separation in `std` so callers can pre-reserve and reuse buffers across hot loops without allocating (`sreserve`/`vreserve` validate `cap >= 0` and are no-ops in Python; `vclear` clears vacated slots for GC safety).

### Portable Modules (Python + Oasis32)
- [ ] **`file`:** Portable binary file, directory, and CWD module (backed by `lib/oafs` + `DOS_GET_CWD`/`DOS_SET_CWD` on Oasis32, Python stdlib on host).
  - **Handles & ownership:** Generation-tagged integer FDs (zero heap alloc) indexing a small fixed table (e.g., 16 slots) owned by `itty_vm_stub` (with one lazily initialized `oafs_disk`), auto-cleaned on exit, invalidated on disk removal (`BIOS_DISK_STATUS`), and enforcing `oafs` single-writer aliasing (`ERR_BUSY`).
  - **Error model:** Programming bugs (wrong types, negative `max_len`, invalid `mode`/`whence`) raise `ERR_TYPE`/`ERR_DOMAIN`. All I/O/FS failures are recoverable and return negative `int` error codes directly—including from object-returning functions (`isint(r)` = error, no global `last_err`).
  - **Constants & helpers:** `SEEK_SET` (`0`), `SEEK_CUR` (`1`), `SEEK_END` (`2`); `OK` (`0`), `ERR_IO` (`-1`), `ERR_NOT_FOUND` (`-2`), `ERR_EXISTS` (`-3`), `ERR_IS_DIR` (`-4`), `ERR_NOT_DIR` (`-5`), `ERR_NOT_EMPTY` (`-6`), `ERR_NO_SPACE` (`-7`), `ERR_READ_ONLY` (`-8`), `ERR_NO_DEVICE` (`-9`), `ERR_TOO_MANY` (`-10`), `ERR_BUSY` (`-11`), `ERR_BAD_FD` (`-12`), `ERR_INVALID` (`-13`); `err_str(code)`.
  - **Stream I/O (binary modes `"r"`, `"w"`, `"a"`, `"r+"`, `"w+"`):** `open(path, mode)` → `fd >= 0 | <0`, `close(fd)` → `0 | <0`, `read_into(fd, buf, max_len)` → `n >= 0 | <0` (reuses `buf` capacity, sets `slen(buf) = n`), `write(fd, buf)` → `n >= 0 | <0`, `seek(fd, off, whence)` → `pos >= 0 | <0` (`< 0` → `ERR_INVALID`, `> EOF` clamps to EOF), `tell(fd)` → `pos >= 0 | <0`, `truncate(fd)` → `0 | <0` (at current cursor).
  - **Whole-file conveniences:** `read_all(path)` → `str | <0`, `read_all_into(path, buf)` → `n >= 0 | <0`, `write_all(path, buf)` → `0 | <0`.
  - **Directories, metadata & CWD:** `stat(path)` → `map { is_dir, size } | <0`, `listdir(path)` → `vec<str> | <0` (excluding `.`/`..`), `mkdir(path)` → `0 | <0`, `remove(path)` → `0 | <0` (file or empty dir), `rename(old, new)` → `0 | <0` (supports cross-dir move), `getcwd()` → `str | <0`, `chdir(path)` → `0 | <0`.
- [ ] **`time`:** Portable monotonic clock and sleep module (backed by `BIOS_TIME_US` on Oasis32 and `time.monotonic_ns`/`time.sleep` in Python).
  - **30-bit wrapping timestamps:** Anchor 64-bit `start_us` at VM startup and mask elapsed ticks to `[0, 2^30 - 1]` (`0x3FFF_FFFF`) so `now - prev` never overflows 31-bit signed `int` (`ms()` wraps ≈ 12.4 days; `us()` wraps ≈ 17.9 min).
  - **API:** `ms()` → `int`, `us()` → `int`, `elapsed(now, prev)` → `int` (`(now - prev) & 0x3FFF_FFFF`), `sleep_ms(ms)` → `null`, `sleep_us(us)` → `null` (`< 0` → `ERR_DOMAIN`). Both `sleep_ms` and `sleep_us` cooperatively call `DOS_SYS_YIELD` every ~16 ms on Oasis32 (so short `< 16 ms` sleeps stay tight/accurate while long sleeps keep DOS responsive).

### Oasis32-Specific Modules (`oasis32-*`)
- [ ] **`oasis32-dos`:** Cooperative shell/UI integration over `lib/dos/include/dos_abi.h` (excluding `DOS_CONSOLE_PUTS` → `std.print` and `DOS_GET_CWD`/`DOS_SET_CWD` → `file`).
  - **API:** `yield()` → `null` (`DOS_SYS_YIELD`), `set_gui_enabled(en)` → `null` (`DOS_SET_GUI_ENABLED`), `is_gui_enabled()` → `bool` (requires adding `DOS_GET_GUI_ENABLED` to Oasis32 DOS so DOS remains the single source of truth), `console_clear()` → `null` (`DOS_CONSOLE_CLEAR`, clears scrollback even when GUI disabled), `set_busy_prompt(label)` → `null` (`DOS_UI_SET_BUSY_PROMPT`; `null` or `""` reverts to default; embedded NUL → `ERR_DOMAIN`), `response_set_enabled(en, prompt)` → `null` (`DOS_RESPONSE_SET_ENABLED`; `str | null`), `response_read()` → `str` (`DOS_RESPONSE_READ`), `response_try_read()` → `str | null` (`DOS_RESPONSE_TRY_READ`; `ERR_DOMAIN` if response mode disabled).
  - **Console-disable interaction (agreed):** `std.print(...)` continues calling `DOS_CONSOLE_PUTS` when GUI is disabled (safely buffering into DOS's hidden scrollback without touching Video RAM). On fatal errors (`ERR_*`, `assert`, `fail`), `itty_vm_stub` unconditionally calls `DOS_SET_GUI_ENABLED(1)` before printing the diagnostic/backtrace (in addition to writing `/tmp/error`).
- [ ] **`oasis32-gfx`:** Monolithic display module covering all 4 composited layers + VSYNC with bounds-checked `str` buffer/region APIs: `FRAMEBUF` (640×480 1 bpp) region/range blits & fills, `TEXT_BUF`/`TEXT_ATTR` cell/region blits & `BIOS_BLK_TEXT` cursor/scroll helpers, `FONT_RAM` glyph upload + `BIOS_VIDEO_RESET_FONT`, `SPRITE_OAM`/`SPRITE_PAT` (16 slots, 111 patterns), `VIDEO_CTRL` layer toggles, and `BIOS_VIDEO_FRAME_COUNT`/`WAIT_VSYNC`.
- [ ] **`oasis32-input`:** Keyboard event queue (`read`/`try_read`/`flush`), 6-key rollover `state`, `keycode_to_ascii`, typematic repeat config, and mouse position/button queues, live `state`, and `set_pos`, plus keycode/modifier/button constants (`BIOS_BLK_INPUT`, `0x30–0x3F`).
- [ ] **`oasis32-audio`:** Piezo buzzer tone output (`BIOS_AUDIO_TONE`, `0x60`), kept separate to accommodate future digital audio / TRS line-out BIOS capabilities.
- [ ] **`oasis32-led`:** Status LED control (`BIOS_LED_READ`/`WRITE`, `0x70–0x71`).
- [ ] **`oasis32-sys`:** System-level queries and control—BIOS version (`BIOS_SYS_VERSION`), DOS version (when available), reboot (`BIOS_SYS_REBOOT`), and future system-level services.
- [ ] **`oasis32-serial`:** Raw UART byte/buffer I/O (`read`/`try_read`/`write`/`try_write`) and serial stats (`get_stats`/`reset_stats`) (`BIOS_BLK_SERIAL`, `0x10–0x15`).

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
