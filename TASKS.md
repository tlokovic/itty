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

**Design Guideline — Unprefixed On-System Names & Help Index:** Oasis32-specific modules do **not** use an `oasis32-` prefix in module import names (`imp d "dos"`, `"video"`, `"input"`, etc.) or helpfile names (`itty-dos.txt`, `itty-video.txt`, etc.)—the prefix is redundant on-system and the files are already scoped under `itty/oasis32/`. Add each new module's helpfile to the `TOPICS` (and `See also`) list in `helpfiles/itty.txt` (labeling Oasis32-specific ones clearly).

**Design Guideline — Zero-Allocation Hot Paths:** Binding APIs used in polling or I/O loops should avoid allocating heap objects per call by accepting caller-owned reusable buffers/containers (`str`, `vec`, `map`) and/or providing batch-drain forms, preventing GC pauses from dropping input/serial events or hitching 60 Hz frames.

**Testing Strategy & Binding Seam:**
- **Binding architecture (`host_ops->call_ext`):** Keep `itty_core` 100% pure (zero BIOS/DOS/OAFS/VRAM dependencies) by placing `file`, `time`, and Oasis32-specific module implementations in `oasis32/bindings/` and dispatching `bi_id >= ITTY_BI_EXT_BASE` through `host_ops->call_ext(vm, bi_id, args, argc)`. Both `itty_vm_stub` and `ittytest` link the real bindings; unit tests may supply a custom `host_ops` when mocking destructive/blocking calls.
- **Real hardware vs. pure unit tests:** Safe, non-blocking hardware calls (`time`, `file` in `/tmp/ittytest_work`, `gfx` VRAM/sprites/vsync, `dos` GUI toggle/yield, `led`, `audio` tone/stop + domain errors, `sys` version/gc/heap, non-blocking `input`) run directly against real hardware in `.ittytest` suites (restoring state afterward). Blocking, destructive (`restart`), or synthetic-burst behaviors (2-D copy, attr validation, key/mouse unpacking, `mouse_pos_drain` summing) are separated into pure helpers unit-tested in RAM with `TEST_GUARDED_BUF` canaries (plus mock `host_ops` where needed).
- **Split `.ittytest` suites:** `itty_conformance.S` reuses `conf_test_buf` (32 KB) sequentially:
  - `ittytests/lang.ittytest`, `ittytests/types.ittytest`, `ittytests/modules.ittytest` — core language + `std`/`opfuncs` (in-RAM mock VFS on Oasis32).
  - `ittytests/io.ittytest` — portable `file` + `time` tests (Python `TemporaryDirectory`; Oasis32 isolated `/tmp/ittytest_work` directory on real OasisFS, cleaned before/after each `@TEST` with CWD saved/restored, exercising the real `lib/oafs` + DOS CWD stack with 0 B memdisk RAM).
  - `oasis32/ittytests/*.ittytest` — Oasis32-specific module tests (`dos`, `video`, `input`, etc.), one file or split by subsystem.

*(Follow the standard workflow: align on each module's API and spec in `helpfiles/` / `oasis32/helpfiles/` → tests → Python implementation for portable modules → Oasis32 RV32 asm + hardware verification.)*

### Prerequisites (`std`, `ittyc` & Test Harness)
- [x] **Reorganize conformance tests to `.ittytest` suites & wildcard `ittytest` runner:**
  - Switched conformance test file extension to `.ittytest`.
  - Updated `ittytest` (via `lib/glob`, shrinking `CONF_FILE_BUF_CAP` from 128 KB to 32 KB) and `python/itty_test.py` to accept multiple paths / wildcard patterns and print each file as it runs; `ittytest` defaults to `/lib/ittytest/*.ittytest` when invoked with no path.
  - Split `itty_tests.txt` (254 tests) into `ittytests/lang.ittytest` (126), `ittytests/types.ittytest` (71), and `ittytests/modules.ittytest` (57).
  - Updated `itty` installer packaging to install `ittyc` into `/bin/ittyc`, `ittytest` into `/lib/ittytest/ittytest`, and both `ittytests/*.ittytest` and `oasis32/ittytests/*.ittytest` into `/lib/ittytest/`.
- [x] **Container capacity management (`sreserve`, `sclear`, `vreserve`, `vclear`):** Expose existing `Str`/`Vec` capacity (`RawBuf`/`ValBuf` `cap`) vs. active `len` separation in `std` so callers can pre-reserve and reuse buffers across hot loops without allocating (`sreserve`/`vreserve` validate `cap >= 0` and are no-ops in Python; `vclear` clears vacated slots for GC safety).
- [x] **Compile-time built-in integer constants (`ittyc` Phase 2):** Allow built-in modules (`file`, `video`, `input`, `keycodes`, `cp437`, `led`, etc.) to export integer constants resolved statically at compile time directly to integer-literal opcodes (0 B in `itty_vm_stub`, 0 B runtime heap/`Env`, and 0 B in `"ITBC"` for unused constants).

### Portable Modules (Python + Oasis32)
- [x] **`file`:** Portable binary file, directory, and CWD module with OAFS-native semantics (backed by `lib/oafs` + `DOS_GET_CWD`/`DOS_SET_CWD` on Oasis32, Python stdlib on host).
  - **Handles, ownership & dynamic aliasing:** Generation-tagged integer FDs (zero heap alloc) indexing a 16-slot fixed table owned by `itty_vm_stub` (with one lazily initialized `oafs_disk`), auto-cleaned on exit and invalidated on disk removal (`BIOS_DISK_STATUS`). No POSIX open modes: multiple FDs may open the same file (`head_lba` on Oasis32; `(st_dev, st_ino)` on Python), while `write`/`truncate` fail with `ERR_BUSY` if any *other* active FD references the same file, and `remove`/`move`/`write_all`/`append_all` fail with `ERR_BUSY` if the target file has *any* open FD.
  - **Error model:** Programming bugs (wrong types, negative `max_len`, invalid `whence`) raise `ERR_TYPE`/`ERR_DOMAIN`. All I/O/FS failures are recoverable and return negative `int` error codes directly—including from object-returning functions (`isint(r)` = error, no global `last_err`). File-content operations reject directories with `ERR_IS_DIR`.
  - **Constants & helpers:** `SEEK_SET` (`0`), `SEEK_CUR` (`1`), `SEEK_END` (`2`); `OK` (`0`), `ERR_IO` (`-1`), `ERR_NOT_FOUND` (`-2`), `ERR_EXISTS` (`-3`), `ERR_IS_DIR` (`-4`), `ERR_NOT_DIR` (`-5`), `ERR_NOT_EMPTY` (`-6`), `ERR_NO_SPACE` (`-7`), `ERR_READ_ONLY` (`-8`), `ERR_NO_DEVICE` (`-9`), `ERR_TOO_MANY` (`-10`), `ERR_BUSY` (`-11`), `ERR_BAD_FD` (`-12`), `ERR_INVALID` (`-13`); `err_str(code)`.
  - **Stream I/O (OAFS-native):** `open(path)` → `fd >= 0 | <0` (existing regular file at cursor 0; `ERR_NOT_FOUND` if missing, `ERR_IS_DIR` if dir), `create(path)` → `fd >= 0 | <0` (exclusive: creates new empty file at cursor 0; `ERR_EXISTS` if path exists), `close(fd)` → `0 | <0`, `read_into(fd, buf, max_len)` → `n >= 0 | <0` (reuses `buf` capacity, sets `slen(buf) = n`), `write(fd, buf)` → `n >= 0 | <0` (writes all `slen(buf)` bytes or returns `< 0`, matching `oafs_file_write`), `seek(fd, off, whence)` → `pos >= 0 | <0` (clamps both `< 0` → `0` and `> EOF` → `EOF`, matching `oafs_file_seek`), `tell(fd)` → `pos >= 0 | <0`, `truncate(fd)` → `0 | <0` (at current cursor).
  - **Whole-file conveniences:** `read_all(path)` → `str | <0`, `read_all_into(path, buf)` → `n >= 0 | <0`, `write_all(path, buf)` → `0 | <0` (create-or-overwrite), `append_all(path, buf)` → `0 | <0` (create-or-append).
  - **Directories, metadata & CWD:** `stat(path)` → `map { is_dir, size } | <0` (`size` is `0` for directories), `listdir(path)` → `vec<str> | <0` (excluding `.`/`..`), `mkdir(path)` → `0 | <0`, `remove(path)` → `0 | <0` (file or empty dir), `move(old, new)` → `0 | <0` (cross-dir move; fails with `ERR_EXISTS` if `new` exists, same-path is a no-op, matching `oafs_dir_move`), `getcwd()` → `str | <0`, `chdir(path)` → `0 | <0`.
- [x] **`time`:** Portable monotonic clock and sleep module (backed by `BIOS_TIME_US` on Oasis32 and `time.monotonic_ns`/`time.sleep` in Python).
  - **30-bit wrapping timestamps:** Anchor 64-bit `start_us` at VM startup and mask elapsed ticks to `[0, 2^30 - 1]` (`0x3FFF_FFFF`) so `now - prev` never overflows 31-bit signed `int` (`ms()` wraps ≈ 12.4 days; `us()` wraps ≈ 17.9 min).
  - **API:** `ms()` → `int`, `us()` → `int`, `elapsed(now, prev)` → `int` (`(now - prev) & 0x3FFF_FFFF`), `sleep_ms(ms)` → `null`, `sleep_us(us)` → `null` (`< 0` → `ERR_DOMAIN`). Both `sleep_ms` and `sleep_us` cooperatively call `DOS_SYS_YIELD` every ~16 ms on Oasis32 (so short `< 16 ms` sleeps stay tight/accurate while long sleeps keep DOS responsive).

### Oasis32-Specific Modules (`oasis32/bindings/`, unprefixed on-system)
- [x] **`dos`:** Cooperative shell/UI integration over `lib/dos/include/dos_abi.h` (excluding `DOS_CONSOLE_PUTS` → `std.print` and `DOS_GET_CWD`/`DOS_SET_CWD` → `file`).
  - **API:** `yield()` → `null` (`DOS_SYS_YIELD`), `set_gui_enabled(en)` → `null` (`DOS_SET_GUI_ENABLED`), `is_gui_enabled()` → `bool` (`DOS_GET_GUI_ENABLED`, single source of truth in DOS), `console_clear()` → `null` (`DOS_CONSOLE_CLEAR`, clears scrollback even when GUI disabled), `set_busy_prompt(label)` → `null` (`DOS_UI_SET_BUSY_PROMPT`; `null` or `""` reverts to default; embedded NUL → `ERR_DOMAIN`), `response_set_enabled(en, prompt)` → `null` (`DOS_RESPONSE_SET_ENABLED`; `str | null`), `response_read()` → `str` (`DOS_RESPONSE_READ`), `response_try_read()` → `str | null` (`DOS_RESPONSE_TRY_READ`; `ERR_DOMAIN` if response mode disabled).
  - **Console-disable interaction (agreed):** `std.print(...)` continues calling `DOS_CONSOLE_PUTS` when GUI is disabled (safely buffering into DOS's hidden scrollback without touching Video RAM). On fatal errors (`ERR_*`, `assert`, `fail`), `itty_vm_stub` unconditionally calls `DOS_SET_GUI_ENABLED(1)` before printing the diagnostic/backtrace (in addition to writing `/tmp/error`).
- [ ] **`video`:** Monolithic, zero-allocation display module covering all 4 composited layers + VSYNC (`video.txt`, `BIOS_BLK_VIDEO`, `BIOS_BLK_TEXT`). Every call is bounds-checked (`ERR_DOMAIN` on out-of-range coords/offsets/lengths or non-zero reserved bits, validated before writing so no partial writes occur). Higher-level drawing primitives deferred to a possible future `draw` module.
  - **Constants:** Geometry (`WIDTH=640`, `HEIGHT=480`, `FB_STRIDE=80`, `FB_SIZE=38400`, `TEXT_COLS=80`, `TEXT_ROWS=60`, `TEXT_SIZE=4800`, `FONT_GLYPHS=256`, `FONT_SIZE=2048`, `SPRITE_SLOTS=16`, `SPRITE_PATTERNS=111`, `SPRITE_PAT_SIZE=64`), `ATTR_NORMAL`/`ATTR_REVERSE`, `SPRITE_*` flags/blend modes, `CTRL_*` (`VIDEO_CTRL` bits).
  - **VSYNC & layer control:** `frame_count()` → `int` (30-bit masked, wraps ≈ 207 d), `wait_vsync()` → `int`, `get_ctrl()` → `int`, `set_ctrl(flags)` → `null`.
  - **Layer 1 (`FRAMEBUF`, 80×480 B):** `fb_clear(byte)`, `fb_write_range(dst_off, src, src_off, len)`, `fb_read_range(src_off, dst, dst_off, len)`, `fb_write_rect(x_bytes, y, src, src_off, src_stride, w_bytes, h)`, `fb_read_rect(x_bytes, y, dst, dst_off, dst_stride, w_bytes, h)`.
  - **Layer 3 (`TEXT_BUF`, `TEXT_ATTR`, `FONT_RAM`, `BIOS_BLK_TEXT`):** `text_write_range`/`text_read_range`, `text_write_rect`/`text_read_rect`, `attr_write_range`/`attr_read_range`, `attr_write_rect`/`attr_read_rect` (strictly rejecting non-zero reserved bits `[7:1]` with `ERR_DOMAIN`), `font_write(first, src, src_off, count)`/`font_read(first, dst, dst_off, count)`, `font_reset()`, `text_clear()`, `text_putc(ch)`, `text_puts(s)`, `text_set_cursor(col, row)`, `text_cursor_col()`, `text_cursor_row()`, `text_set_cursor_state(vis, blink_frames)`, `text_scroll_up(lines)`, `text_scroll_down(lines)`, `text_set_attr(attr)`, `text_get_attr()`.
  - **Layers 2 & 4 (Sprites):** `sprite_set(slot, x, y, pat, flags)` (atomic `(x, y)` word write; rejects reserved flags/blend `3<<4`), `sprite_move(slot, x, y)`, `sprite_disable(slot)`, `sprite_disable_all()`, `sprite_pat_write(first, src, src_off, count)`, `sprite_pat_read(first, dst, dst_off, count)`.
- [ ] **`input`:** Zero-allocation keyboard and mouse module over `BIOS_BLK_INPUT` (`0x30–0x3F`, `bios-input.txt`) using caller-reused maps/vecs.
  - **Constants:** `MOD_LCTRL`..`MOD_RGUI` (`0x01..0x80`), `MOUSE_BTN_LEFT` (`1`), `MOUSE_BTN_RIGHT` (`2`), `MOUSE_BTN_MIDDLE` (`4`), `MOUSE_BTN_SIDE1` (`8`), `MOUSE_BTN_SIDE2` (`16`).
  - **Keyboard:** `key_read(out_map)` → `null` & `key_try_read(out_map)` → `bool` (populating `code`, `mods`, `down` (`bool`), `repeat` (`bool`)), `key_flush()`, `key_state(out_vec)` → `mods` (clears & writes `0..6` held keycodes into `out_vec`), `key_to_ascii(code, mods)` → `int`, `key_set_repeat(delay_ms, rate_ms)`, `key_repeat_delay()` → `int`, `key_repeat_rate()` → `int`.
  - **Mouse:** `mouse_pos_read(out_map)` → `null` & `mouse_pos_try_read(out_map)` → `bool` (`x`, `y`, `dx`, `dy`, `dwheel`), `mouse_pos_drain(out_map)` → `count` (drains queued motion events summing `dx`/`dy`/`dwheel` + latest `x`/`y`, or populates `x`/`y` from `BIOS_MOUSE_STATE` with `0` deltas when empty), `mouse_pos_flush()`, `mouse_btn_read(out_map)` → `null` & `mouse_btn_try_read(out_map)` → `bool` (`btn`, `state`, `down` (`bool`), `x`, `y`), `mouse_btn_flush()`, `mouse_state(out_map)` (`buttons`, `x`, `y`), `mouse_set_pos(x, y)`.
- [ ] **`keycodes`:** Compile-time-only constant module exporting Oasis32 keycodes from `include/abi/keycodes.h` (e.g., `imp key "keycodes"; key.ESC`, `key.ENTER`, `key.UP`, `key.A`, etc.) with 0 B runtime RAM overhead.
- [ ] **`cp437`:** Compile-time-only constant module exporting named CP437 box-drawing, shading, arrow, and symbol byte values (`help cp437`) with 0 B runtime RAM overhead.
- [ ] **`audio`:** Piezo buzzer tone output over `BIOS_BLK_AUDIO` (`0x60`), kept separate for future digital/PCM audio over TRS line-out.
  - **API:** `tone(freq_hz)` → `null` (`0` = silence, `16..20000` Hz = 50% square wave, else `ERR_DOMAIN`), `stop()` → `null` (alias for `tone(0)`).
- [ ] **`led`:** Status LED control over `BIOS_BLK_LED` (`0x70–0x71`).
  - **Constants:** `RED` (`0`), `GREEN` (`1`), `BLUE` (`2`).
  - **API:** `write(idx, on)` → `null` (`idx` in `0..2`, `on` is `bool`), `read(idx)` → `bool`.
- [ ] **`sys`:** System-level queries, control, and VM heap/GC control (`BIOS_BLK_SYS`, `0x00–0x01`, plus future `DOS_SYS_VERSION`).
  - **API:** `bios_version()` → `int` (packed `(maj << 16) | (min << 8) | pat` from `BIOS_SYS_VERSION`), `dos_version()` → `int` (same packed format via `DOS_SYS_VERSION`), `restart()` → *(does not return; `BIOS_SYS_REBOOT`)*, `gc()` → `null` (forces `itty_gc_collect`), `heap_free()` → `int` & `heap_used()` → `int` (zero-alloc live semi-space byte counts).
- [ ] **`serial`:** Raw UART byte and bulk buffer I/O over `BIOS_BLK_SERIAL` (`0x10–0x15`, 921,600 baud 8N1, no flow control).
  - **Constants:** `BAUD` (`921600`).
  - **Single-byte I/O:** `read_byte()` → `int` (`0..255`), `try_read_byte()` → `int | null`, `write_byte(b)` → `null`, `try_write_byte(b)` → `bool`.
  - **Bulk buffer I/O (zero-alloc hot path):** `try_read_into(buf, max_len)` → `int` (`0..max_len` bytes read; reuses `buf` capacity, sets `slen(buf) = n`, drains UART RX in native asm), `write(buf)` → `null` (blocking), `try_write(buf, off, len)` → `int` (`0..len` bytes enqueued without blocking; bounds-checked).
  - **Diagnostics:** `get_stats(out_map)` → `null` (`rx_bytes`, `tx_bytes`, `rx_overrun`, `rx_framing`, `rx_break`, `boot_retries`, masked to 30 bits), `reset_stats()` → `null`.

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
