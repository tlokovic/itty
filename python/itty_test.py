#!/usr/bin/env python3
"""Data-driven black-box test runner for the itty language.

Reads CP437-encoded `.ittytest` files (default: `../ittytests/*.ittytest`
relative to this script) and runs each @TEST in a temporary directory via
subprocess, checking exact return codes and exact raw stdout bytes (ignoring
diagnostic lines prefixed with "ERROR:").

Usage:
  python itty_test.py [--cmd "python itty.py"] [-v] [test_file_or_glob ...]

The interpreter command can also be set via the ITTY_CMD environment variable.
"""

from __future__ import annotations

import argparse
import glob
import os
import shlex
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

_HERE = Path(__file__).resolve().parent
_DEFAULT_ITTY = [sys.executable, str(_HERE / "itty.py")]
_DEFAULT_TESTS = _HERE.parent / "ittytests" / "*.ittytest"

_ERROR_CODES = {
    "ERR_LOAD": 1,
    "ERR_LEX": 2,
    "ERR_SYNTAX": 3,
    "ERR_NAME": 4,
    "ERR_TYPE": 5,
    "ERR_CALL": 6,
    "ERR_DOMAIN": 7,
    "ERR_RESOURCE": 8,
    "ERR_FAIL": 9,
}


@dataclass
class TestCase:
    name: str
    entry: str
    files: dict[str, bytes]
    args: list[str]
    expected_rc: int
    expected_output: bytes
    line_no: int


def _strip_eol(line: bytes) -> bytes:
    if line.endswith(b"\r\n"):
        return line[:-2]
    if line.endswith(b"\n"):
        return line[:-1]
    return line


def _norm_lf(line: bytes) -> bytes:
    if line.endswith(b"\r\n"):
        return line[:-2] + b"\n"
    return line


def parse_test_file(path: Path) -> list[TestCase]:
    raw_lines = path.read_bytes().splitlines(keepends=True)
    tests: list[TestCase] = []
    i = 0
    n = len(raw_lines)

    while i < n:
        stripped = _strip_eol(raw_lines[i])
        if not stripped or stripped.startswith(b"#"):
            i += 1
            continue

        if not stripped.startswith(b"@TEST "):
            raise ValueError(
                f"{path}:{i + 1}: expected '@TEST <name>', got {stripped!r}"
            )

        start_line = i + 1
        name = stripped[6:].strip().decode("cp437")
        if not name:
            raise ValueError(f"{path}:{start_line}: @TEST missing test name")
        i += 1

        args: list[str] = []
        files: dict[str, bytearray] = {}
        entry: str | None = None
        current_file: str | None = None

        # Read optional @ARGS, @FILE, and source lines until @EXPECT_RC
        while i < n:
            line = raw_lines[i]
            s = _strip_eol(line)
            if s.startswith(b"@"):
                if s.startswith(b"@ARGS "):
                    if files:
                        raise ValueError(
                            f"{path}:{i + 1}: @ARGS must appear before source/@FILE"
                        )
                    args = s[6:].decode("cp437").split()
                    i += 1
                    continue
                if s.startswith(b"@FILE "):
                    rel = s[6:].strip().decode("cp437")
                    if not rel:
                        raise ValueError(f"{path}:{i + 1}: @FILE missing path")
                    if entry is None:
                        entry = rel
                    current_file = rel
                    files.setdefault(rel, bytearray())
                    i += 1
                    continue
                break
            else:
                if current_file is None:
                    entry = "main.ity"
                    current_file = "main.ity"
                    files[current_file] = bytearray()
                files[current_file].extend(_norm_lf(line))
                i += 1

        # Empty test (no source lines and no @FILE) defaults to empty main.ity
        if entry is None:
            entry = "main.ity"
            files["main.ity"] = bytearray()

        if i >= n or not _strip_eol(raw_lines[i]).startswith(b"@EXPECT_RC "):
            got = _strip_eol(raw_lines[i]) if i < n else b"<EOF>"
            raise ValueError(
                f"{path}:{i + 1}: expected '@EXPECT_RC <rc>', got {got!r}"
            )
        rc_str = _strip_eol(raw_lines[i])[11:].strip().decode("ascii")
        if rc_str in _ERROR_CODES:
            expected_rc = _ERROR_CODES[rc_str]
        else:
            try:
                expected_rc = int(rc_str, 10)
            except ValueError as exc:
                raise ValueError(
                    f"{path}:{i + 1}: invalid @EXPECT_RC value {rc_str!r}"
                ) from exc
        i += 1

        if i >= n or _strip_eol(raw_lines[i]) != b"@EXPECT_OUTPUT":
            got = _strip_eol(raw_lines[i]) if i < n else b"<EOF>"
            raise ValueError(
                f"{path}:{i + 1}: expected '@EXPECT_OUTPUT', got {got!r}"
            )
        i += 1

        expected_out = bytearray()
        while i < n:
            line = raw_lines[i]
            s = _strip_eol(line)
            if s.startswith(b"@"):
                break
            expected_out.extend(_norm_lf(line))
            i += 1

        if i >= n or _strip_eol(raw_lines[i]) != b"@END_TEST":
            got = _strip_eol(raw_lines[i]) if i < n else b"<EOF>"
            raise ValueError(
                f"{path}:{i + 1}: expected '@END_TEST', got {got!r}"
            )
        i += 1

        tests.append(
            TestCase(
                name=name,
                entry=entry,
                files={k: bytes(v) for k, v in files.items()},
                args=args,
                expected_rc=expected_rc,
                expected_output=bytes(expected_out),
                line_no=start_line,
            )
        )

    return tests


def _filter_error_lines(data: bytes) -> bytes:
    """Drop diagnostic lines beginning with 'ERROR:' (for single-stream consoles)."""
    out = bytearray()
    for line in data.splitlines(keepends=True):
        if line.startswith(b"ERROR:"):
            continue
        out.extend(line)
    return bytes(out)


def run_test(cmd: list[str], tc: TestCase) -> tuple[bool, str]:
    with tempfile.TemporaryDirectory(prefix="itty_test_") as tmp:
        root = Path(tmp)
        for rel_path, content in tc.files.items():
            full = root / rel_path
            full.parent.mkdir(parents=True, exist_ok=True)
            full.write_bytes(content)

        work_dir = root / "__work__"
        work_dir.mkdir()
        entry_path = root / tc.entry
        proc = subprocess.run(
            [*cmd, str(entry_path), *tc.args],
            cwd=str(work_dir),
            capture_output=True,
            timeout=15,
        )

    actual_out = _filter_error_lines(proc.stdout)
    errors: list[str] = []
    if proc.returncode != tc.expected_rc:
        errors.append(f"RC mismatch: expected {tc.expected_rc}, got {proc.returncode}")
    if actual_out != tc.expected_output:
        errors.append(
            f"stdout mismatch:\n"
            f"  expected: {tc.expected_output!r}\n"
            f"  actual:   {actual_out!r}"
        )
    if errors:
        detail = "\n".join(errors)
        if proc.stderr:
            detail += f"\n  stderr:   {proc.stderr!r}"
        return False, detail
    return True, ""


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Run data-driven itty conformance tests."
    )
    parser.add_argument(
        "test_files",
        nargs="*",
        help="Path(s) or wildcard pattern(s) for .ittytest files (default: ../ittytests/*.ittytest)",
    )
    parser.add_argument(
        "--cmd",
        default=None,
        help="Interpreter command (overrides ITTY_CMD env var)",
    )
    parser.add_argument(
        "-v",
        "--verbose",
        action="store_true",
        help="Print every test result",
    )
    parser.add_argument(
        "-k",
        "--filter",
        default=None,
        help="Only run tests whose name contains this substring",
    )
    ns = parser.parse_args()

    if ns.cmd is not None:
        cmd = shlex.split(ns.cmd, posix=(os.name != "nt"))
    elif os.environ.get("ITTY_CMD"):
        cmd = shlex.split(os.environ["ITTY_CMD"], posix=(os.name != "nt"))
    else:
        cmd = list(_DEFAULT_ITTY)

    patterns = ns.test_files if ns.test_files else [str(_DEFAULT_TESTS)]
    resolved_files: list[Path] = []
    for pat in patterns:
        if any(c in pat for c in "*?["):
            matches = sorted(Path(p) for p in glob.glob(pat) if Path(p).is_file())
            if not matches:
                print(f"ERROR: pattern matched no files: {pat}", file=sys.stderr)
                sys.exit(1)
            resolved_files.extend(matches)
        else:
            p = Path(pat)
            if not p.is_file():
                print(f"ERROR: test file not found: {pat}", file=sys.stderr)
                sys.exit(1)
            resolved_files.append(p)

    passed = 0
    failed = 0
    for test_path in resolved_files:
        tests = parse_test_file(test_path)
        if ns.filter:
            tests = [t for t in tests if ns.filter in t.name]
        if not tests:
            continue
        print(f"Running {test_path} ... ({len(tests)} tests)")
        for tc in tests:
            ok, detail = run_test(cmd, tc)
            if ok:
                passed += 1
                if ns.verbose:
                    print(f"PASS  {tc.name}")
            else:
                failed += 1
                print(f"FAIL  {tc.name} (line {tc.line_no})")
                print(detail)

    print(f"\nRan {passed + failed} tests across {len(resolved_files)} file(s): {passed} passed, {failed} failed.")
    sys.exit(0 if failed == 0 else 1)


if __name__ == "__main__":
    main()
