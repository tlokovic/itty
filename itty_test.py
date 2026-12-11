#!/usr/bin/env python3
"""Black-box conformance test suite for the itty language.

Runs verbatim .ity programs in temporary directories via subprocess and asserts
exact exit codes and exact raw stdout bytes.

Configure the interpreter command via:
  * CLI flag:  python itty_test.py --cmd "python itty.py"
  * Env var:   ITTY_CMD="qemu-riscv32 ./itty" python itty_test.py
"""

from __future__ import annotations

import os
import shlex
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

_DEFAULT_ITTY = [sys.executable, str(Path(__file__).resolve().parent / "itty.py")]
ITTY_CMD: list[str] = list(_DEFAULT_ITTY)


def _resolve_cmd_from_env() -> list[str]:
    env_val = os.environ.get("ITTY_CMD")
    if env_val:
        return shlex.split(env_val, posix=(os.name != "nt"))
    return list(_DEFAULT_ITTY)


class IttyTestCase(unittest.TestCase):
    """Base class with helpers for running .ity programs via subprocess."""

    def run_itty(
        self,
        files: dict[str, bytes | str] | bytes | str,
        entry: str = "main.ity",
        args: tuple[str, ...] | list[str] = (),
    ) -> tuple[subprocess.CompletedProcess[bytes], Path]:
        if isinstance(files, (bytes, str)):
            file_map: dict[str, bytes | str] = {entry: files}
        else:
            file_map = files

        with tempfile.TemporaryDirectory(prefix="itty_test_") as tmp:
            root = Path(tmp)
            for rel_path, content in file_map.items():
                full = root / rel_path
                full.parent.mkdir(parents=True, exist_ok=True)
                data = content.encode("cp437") if isinstance(content, str) else content
                full.write_bytes(data)

            entry_path = root / entry
            proc = subprocess.run(
                [*ITTY_CMD, str(entry_path), *args],
                capture_output=True,
                timeout=15,
            )
            return proc, entry_path

    def assert_ok(
        self,
        files: dict[str, bytes | str] | bytes | str,
        expected_stdout: bytes = b"",
        *,
        entry: str = "main.ity",
        args: tuple[str, ...] | list[str] = (),
        expected_code: int = 0,
    ) -> subprocess.CompletedProcess[bytes]:
        proc, _ = self.run_itty(files, entry=entry, args=args)
        self.assertEqual(
            proc.returncode,
            expected_code,
            f"Expected exit code {expected_code}, got {proc.returncode}.\n"
            f"stdout={proc.stdout!r}\nstderr={proc.stderr!r}",
        )
        self.assertEqual(
            proc.stdout,
            expected_stdout,
            f"Unexpected stdout.\nstderr={proc.stderr!r}",
        )
        return proc

    def assert_err(
        self,
        files: dict[str, bytes | str] | bytes | str,
        *,
        entry: str = "main.ity",
        args: tuple[str, ...] | list[str] = (),
        require_empty_stdout: bool = False,
    ) -> subprocess.CompletedProcess[bytes]:
        proc, _ = self.run_itty(files, entry=entry, args=args)
        self.assertNotEqual(
            proc.returncode,
            0,
            f"Expected non-zero exit code, got 0.\nstdout={proc.stdout!r}",
        )
        if require_empty_stdout:
            self.assertEqual(
                proc.stdout,
                b"",
                f"Expected no stdout before pre-execution error, got {proc.stdout!r}",
            )
        return proc


# ---------------------------------------------------------------------------
# 1. Spec Example & Basics
# ---------------------------------------------------------------------------


class TestSpecExampleAndBasics(IttyTestCase):
    def test_readme_example(self) -> None:
        # Exact example from README.md (with ../foo.ity present)
        main_src = """\
imp "sys";
imp "val";
imp f_ "../foo.ity";

// Returns a closure that accumulates a running total
var make_summer = fun(step) {
  var total = 0;
  ret fun(items) {
    var i = 0;
    while (lt(i, vlen(items))) {
      var val = vget(items, i);
      if (gt(val, 0)) {
        total = add(total, mul(val, step));
      } else {
        print("Skipping non-positive value\\n");
      }
      i = add(i, 1);
    }
    ret total;
  };
};

var nums = vec();
vpush(nums, 2);
vpush(nums, -5);
vpush(nums, 3);

var sum_by_ten = make_summer(10);
var res = sum_by_ten(nums);

var label = "Result:\\x20";
print(scat(label, fmt(res), "\\n")); // Prints "Result: 50"
"""
        files = {
            "foo.ity": "var unused = 1;\n",
            "sub/main.ity": main_src,
        }
        self.assert_ok(
            files,
            b"Skipping non-positive value\nResult: 50\n",
            entry="sub/main.ity",
        )

    def test_empty_and_comments_only(self) -> None:
        self.assert_ok(b"", b"")
        self.assert_ok(b"   \t\r\n  ", b"")
        self.assert_ok(b"// comment without trailing newline", b"")
        # Arbitrary raw bytes (including NUL, CR, high bytes) allowed in // comments
        self.assert_ok(b"// \x00\x01\x0d\x7f\x80\xff\n", b"")

    def test_left_to_right_evaluation_order(self) -> None:
        src = """\
imp "sys";
imp "val";
var log = fun(tag, v) { print(tag); ret v; };
var f = fun(a, b, c) { print("call"); ret add(a, b, c); };
var r = log("callee,", f)(log("a1,", 1), log("a2,", 2), log("a3,", 3));
print(",", r);
"""
        self.assert_ok(src, b"callee,a1,a2,a3,call,6")

    def test_chained_calls_and_iife(self) -> None:
        src = """\
imp "sys";
imp "val";
var r = fun(a) {
  ret fun(b) {
    ret fun(c) {
      ret add(a, b, c);
    };
  };
}(10)(20)(12);
print(r);
"""
        self.assert_ok(src, b"42")


# ---------------------------------------------------------------------------
# 2. Lexical & Syntactic Rules
# ---------------------------------------------------------------------------


class TestLexicalAndSyntax(IttyTestCase):
    def test_string_escapes_and_raw_bytes(self) -> None:
        # Test all defined escapes plus raw NUL, tab, and high CP437 bytes
        src = (
            b'imp "sys";\n'
            b'print("\\"\\\\\\n\\r\\t\\b\\x00\\x0a\\x7f\\x80\\xaB\\xFf");\n'
            b'print("\x00\x09\x80\xfe\xff");\n'
        )
        expected = (
            b'"\\\n\r\t\x08\x00\x0a\x7f\x80\xab\xff'
            b"\x00\x09\x80\xfe\xff"
        )
        self.assert_ok(src, expected)

    def test_integer_literals_edge_values(self) -> None:
        src = """\
imp "sys";
print(0, ",", -0, ",", 007, ",", -007, ",", 2147483647, ",", -2147483648);
"""
        self.assert_ok(src, b"0,0,7,-7,2147483647,-2147483648")

    def test_lexical_errors_rejected_before_execution(self) -> None:
        prefix = b'imp "sys"; print("SHOULD_NOT_PRINT");\n'
        bad_snippets = [
            b"var x = 2147483648;\n",
            b"var x = -2147483649;\n",
            b"var x = 99999999999999999999;\n",
            b"var x = - 1;\n",
            b"var x = -x;\n",
            b"var x = -;\n",
            b'var s = "\\0";\n',
            b'var s = "\\a";\n',
            b'var s = "\\v";\n',
            b'var s = "\\\'";\n',
            b'var s = "\\X41";\n',
            b'var s = "\\x4";\n',
            b'var s = "\\xGG";\n',
            b'var s = "\\x";\n',
            b'var s = "line1\nline2";\n',
            b'var s = "line1\rline2";\n',
            b'var s = "unterminated',
            b"var x = 1; \x00\n",
            b"var x = 1; \x0b\n",
            b"var x = 1; \x0c\n",
            b"var x = 1; \x7f\n",
            b"var x = 1; \x80\n",
            b"var x = 1; \xff\n",
            b"var x = 1 / 2;\n",
            b"var x = 1 + 2;\n",
        ]
        for snippet in bad_snippets:
            with self.subTest(snippet=snippet):
                self.assert_err(prefix + snippet, require_empty_stdout=True)

    def test_syntax_errors_rejected_before_execution(self) -> None:
        prefix = 'imp "sys"; print("SHOULD_NOT_PRINT");\n'
        bad_snippets = [
            'imp "val";\n',  # imp after statement
            "var x = (1);\n",  # no parenthesized expr
            "if (1) {} else if (1) {}\n",  # else must be followed by {
            ";\n",  # empty statement
            "{ var x = 1; }\n",  # standalone block
            "var f = fun(a,) { ret a; };\n",  # trailing comma in params
            "print(1,);\n",  # trailing comma in args
            "var x = 1\n",  # missing semicolon
            "ret 0;\n",  # ret outside fun
            "if (1) { ret 0; }\n",  # ret in top-level if
            "while (0) { ret 0; }\n",  # ret in top-level while
            "var x = 123abc;\n",
            "var x = 123-4;\n",
        ]
        for snippet in bad_snippets:
            with self.subTest(snippet=snippet):
                self.assert_err(prefix + snippet, require_empty_stdout=True)

    def test_import_keyword_prefix_rejected(self) -> None:
        self.assert_err('imp if "sys";\n', require_empty_stdout=True)
        self.assert_err('imp while "sys";\n', require_empty_stdout=True)

    def test_syntax_error_in_later_module_prevents_earlier_module_execution(self) -> None:
        files = {
            "main.ity": 'imp "a.ity";\nimp "b.ity";\n',
            "a.ity": 'imp "sys";\nprint("A_RAN");\n',
            "b.ity": "var x = ;\n",
        }
        self.assert_err(files, require_empty_stdout=True)


# ---------------------------------------------------------------------------
# 3. Integers & Arithmetic
# ---------------------------------------------------------------------------


class TestIntegersAndArithmetic(IttyTestCase):
    def test_add_sub_mul_basic_and_variadic(self) -> None:
        src = """\
imp "sys";
imp "val";
print(add(1, 2), ",", add(1, 2, 3, -10), ";");
print(sub(10, 3), ",", sub(10, 3, 2, 1), ";");
print(mul(2, 3), ",", mul(2, -3, 4), ";");
print(neg(0), ",", neg(42), ",", neg(-42), ",", neg(2147483647));
"""
        self.assert_ok(src, b"3,-4;7,4;6,-24;0,-42,42,-2147483647")

    def test_arithmetic_overflow_errors(self) -> None:
        cases = [
            "add(2147483647, 1);",
            "add(2147483647, 1, -1);",  # intermediate overflow!
            "add(-2147483648, -1);",
            "sub(-2147483648, 1);",
            "sub(-2147483648, 1, -1);",  # intermediate overflow!
            "sub(2147483647, -1);",
            "mul(2147483647, 2);",
            "mul(2147483647, 2, 0);",  # intermediate overflow!
            "mul(-2147483648, -1);",
            "neg(-2147483648);",
            "div(-2147483648, -1);",
            "div(1, 0);",
            "mod(1, 0);",
            "muldiv(1, 1, 0);",
            "muldiv(-2147483648, -1, 1);",
            "muldiv(100000, 100000, 1);",
        ]
        for expr in cases:
            with self.subTest(expr=expr):
                self.assert_err('imp "val";\n' + expr + "\n")

    def test_div_mod_truncation_and_min_int_mod(self) -> None:
        src = """\
imp "sys";
imp "val";
print(div(7, 2), ",", mod(7, 2), ";");
print(div(-7, 2), ",", mod(-7, 2), ";");
print(div(7, -2), ",", mod(7, -2), ";");
print(div(-7, -2), ",", mod(-7, -2), ";");
print(mod(-2147483648, -1), ";");
print(div(-2147483648, 2), ",", mod(-2147483648, 2));
"""
        self.assert_ok(src, b"3,1;-3,-1;-3,1;3,-1;0;-1073741824,0")

    def test_muldiv_64bit_intermediate(self) -> None:
        src = """\
imp "sys";
imp "val";
print(muldiv(2147483647, 2, 2), ",");
print(muldiv(-2147483648, -2147483648, -2147483648), ",");
print(muldiv(-7, 3, 2), ",");
print(muldiv(7, -3, 2), ",");
print(muldiv(-7, -3, 2), ",");
print(muldiv(7, 3, -2));
"""
        self.assert_ok(src, b"2147483647,-2147483648,-10,-10,10,-10")

    def test_comparisons(self) -> None:
        src = """\
imp "sys";
imp "val";
print(lt(-2147483648, 2147483647), lt(2, 2), lt(3, 2), ",");
print(le(2, 2), le(1, 2), le(3, 2), ",");
print(gt(2147483647, -2147483648), gt(2, 2), gt(1, 2), ",");
print(ge(2, 2), ge(3, 2), ge(1, 2));
"""
        self.assert_ok(src, b"100,110,100,110")


# ---------------------------------------------------------------------------
# 4. Bitwise Operations
# ---------------------------------------------------------------------------


class TestBitwise(IttyTestCase):
    def test_bitwise_ops(self) -> None:
        src = """\
imp "sys";
imp "val";
print(band(15, 7, 3), ",");
print(bor(1, 2, 4), ",");
print(bxor(15, 3, 5), ",");
print(bnot(0), ",", bnot(-1), ",", bnot(2147483647), ",", bnot(-2147483648), ";");
print(shl(1, 0), ",", shl(1, 31), ",", shl(-1, 31), ";");
print(shr_s(-2147483648, 31), ",", shr_s(-2147483648, 1), ",", shr_s(-1, 5), ",", shr_s(7, 0), ";");
print(shr_u(-2147483648, 31), ",", shr_u(-1, 1), ",", shr_u(-1, 0), ",", shr_u(-1, 31));
"""
        self.assert_ok(
            src,
            b"3,7,9,-1,0,-2147483648,2147483647;1,-2147483648,-2147483648;-1,-1073741824,-1,7;1,2147483647,-1,1",
        )

    def test_shift_count_out_of_range(self) -> None:
        for fn in ("shl", "shr_s", "shr_u"):
            for n in (-1, 32, 100, -2147483648):
                with self.subTest(fn=fn, n=n):
                    self.assert_err(f'imp "val"; {fn}(1, {n});\n')


# ---------------------------------------------------------------------------
# 5. Booleans & Control Flow
# ---------------------------------------------------------------------------


class TestBooleansAndControlFlow(IttyTestCase):
    def test_if_else_while_and_booleans(self) -> None:
        src = """\
imp "sys";
imp "val";
if (-5) { print("T"); } else { print("F"); }
if (0) { print("T"); } else { print("F"); }
print(and(2, -3, 1), and(2, 0, 1), or(0, 0, -9), or(0, 0), not(0), not(-9));
"""
        self.assert_ok(src, b"TF101010")

    def test_and_or_eager_evaluation(self) -> None:
        src = """\
imp "sys";
imp "val";
var side = fun(tag, v) { print(tag); ret v; };
print(and(side("a", 0), side("b", 1)), ",");
print(or(side("c", 1), side("d", 0)));
"""
        self.assert_ok(src, b"ab0,cd1")

    def test_non_int_logical_inputs_error(self) -> None:
        cases = [
            'imp "val"; if ("") {}',
            'imp "val"; if (vec()) {}',
            'imp "val"; if (fun() { ret 0; }) {}',
            'imp "val"; while ("a") {}',
            'imp "val"; and(0, "x");',
            'imp "val"; or(1, vec());',
            'imp "val"; not("");',
        ]
        for code in cases:
            with self.subTest(code=code):
                self.assert_err(code + "\n")


# ---------------------------------------------------------------------------
# 6. Strings
# ---------------------------------------------------------------------------


class TestStrings(IttyTestCase):
    def test_string_operations_and_raw_bytes(self) -> None:
        src = """\
imp "sys";
imp "val";
var s = str(3, 65);
print(s, ",", slen(s), ";");
var r1 = sset(s, 1, 0);
var r2 = spush(s, -1);
print(r1, ",", r2, ",", slen(s), ";");
print(sget(s, 0), ",", sget(s, 1), ",", sget(s, 2), ",", sget(s, 3), ";");
var popped = spop(s);
print(popped, ",", slen(s), ";");
print(s);
"""
        self.assert_ok(src, b"AAA,3;0,0,4;65,0,65,255;255,3;A\x00A")

    def test_string_literal_freshness(self) -> None:
        src = """\
imp "sys";
imp "val";
var get_lit = fun() { ret "abc"; };
var a = get_lit();
sset(a, 0, 90);
var b = get_lit();
print(a, ",", b, ",");
var i = 0;
while (lt(i, 2)) {
  var s = "xy";
  print(s);
  sset(s, 0, 33);
  i = add(i, 1);
}
"""
        self.assert_ok(src, b"Zbc,abc,xyxy")

    def test_scat_and_fmt_freshness_and_formatting(self) -> None:
        src = """\
imp "sys";
imp "val";
var a = "hi";
var b = scat(a);
sset(b, 0, 72);
print(a, ",", b, ";");
var c = fmt(a);
sset(c, 0, 88);
print(a, ",", c, ";");
var f = fun() { ret 0; };
var v = vec(1, 2);
print(fmt(-42, "|", "a\\x00\\xff", "|", v, "|", f, "|", print));
"""
        self.assert_ok(src, b"hi,Hi;hi,Xi;-42|a\x00\xff|<vec>|<fun>|<fun>")

    def test_string_errors(self) -> None:
        cases = [
            'imp "val"; str(-1, 0);',
            'imp "val"; sget("a", -1);',
            'imp "val"; sget("a", 1);',
            'imp "val"; sset("a", -1, 65);',
            'imp "val"; sset("a", 1, 65);',
            'imp "val"; spop("");',
            'imp "val"; scat();',
            'imp "val"; scat(1);',
            'imp "val"; fmt();',
            'imp "val"; slen(123);',
        ]
        for code in cases:
            with self.subTest(code=code):
                self.assert_err(code + "\n")


# ---------------------------------------------------------------------------
# 7. Vectors
# ---------------------------------------------------------------------------


class TestVectors(IttyTestCase):
    def test_vector_operations(self) -> None:
        src = """\
imp "sys";
imp "val";
var v = vec(10, "hi");
print(vlen(v), ",", vget(v, 0), ",", vget(v, 1), ";");
var r1 = vset(v, 1, -7);
var r2 = vpush(v, v);
print(r1, ",", r2, ",", vlen(v), ",", vget(v, 1), ",", eq(vget(v, 2), v), ";");
var p = vpop(v);
print(eq(p, v), ",", vlen(v));
"""
        self.assert_ok(src, b"2,10,hi;0,0,3,-7,1;1,2")

    def test_vector_errors(self) -> None:
        cases = [
            'imp "val"; vget(vec(1), -1);',
            'imp "val"; vget(vec(1), 1);',
            'imp "val"; vset(vec(1), -1, 0);',
            'imp "val"; vset(vec(1), 1, 0);',
            'imp "val"; vpop(vec());',
            'imp "val"; vlen("abc");',
        ]
        for code in cases:
            with self.subTest(code=code):
                self.assert_err(code + "\n")


# ---------------------------------------------------------------------------
# 8. Equality & Type Predicates
# ---------------------------------------------------------------------------


class TestEqualityAndPredicates(IttyTestCase):
    def test_type_predicates(self) -> None:
        src = """\
imp "sys";
imp "val";
var f = fun() { ret 0; };
var v = vec();
var s = "a";
print(isint(1), isint(s), isint(v), isint(f), isint(print), ",");
print(isstr(1), isstr(s), isstr(v), isstr(f), isstr(print), ",");
print(isvec(1), isvec(s), isvec(v), isvec(f), isvec(print), ",");
print(isfun(1), isfun(s), isfun(v), isfun(f), isfun(print));
"""
        self.assert_ok(src, b"10000,01000,00100,00011")

    def test_eq_and_ne_semantics(self) -> None:
        src = """\
imp "sys";
imp "val";
var f = fun() { ret 0; };
var v1 = vec(1);
var v2 = vec(1);
var s1 = "a\\x00b";
var s2 = "a\\x00b";
var s3 = "a\\x00c";
print(eq(5, 5), eq(5, 6), ne(5, 6), ",");
print(eq(s1, s2), eq(s1, s3), ne(s1, s2), ",");
print(eq(v1, v1), eq(v1, v2), ne(v1, v2), ",");
print(eq(f, f), ne(f, f), eq(print, print), ne(print, print), eq(f, print), ",");
print(eq(0, ""), eq(0, vec()), eq("", vec()), eq(f, 0));
"""
        self.assert_ok(src, b"101,100,101,01010,0000")


# ---------------------------------------------------------------------------
# 9. Lexical Scoping, Closures, Loops & Recursion
# ---------------------------------------------------------------------------


class TestScopingClosuresAndRecursion(IttyTestCase):
    def test_hoisted_slot_valid_when_initialized_before_call(self) -> None:
        src = """\
imp "sys";
var f = fun() { print(j); ret 0; };
var j = 7;
f();
"""
        self.assert_ok(src, b"7")

    def test_hoisted_slot_error_when_uninitialized(self) -> None:
        cases = [
            'imp "sys"; var f = fun() { print(j); ret 0; }; f(); var j = 7;',
            "var x = x;",
            "var x = 1; if (1) { var y = x; var x = 2; }",
            "var x = 1; if (1) { x = 2; var x = 3; }",
            "x = 1;",
        ]
        for code in cases:
            with self.subTest(code=code):
                self.assert_err(code + "\n")

    def test_redeclaration_errors(self) -> None:
        cases = [
            "var x = 1; var x = 2;",
            "if (1) { var x = 1; var x = 2; }",
            "var f = fun(a, a) { ret a; };",
            "var f = fun(a) { var a = 1; ret a; };",
        ]
        for code in cases:
            with self.subTest(code=code):
                self.assert_err(code + "\n")

    def test_nested_shadowing_preserves_outer(self) -> None:
        src = """\
imp "sys";
var x = 1;
if (1) {
  var x = 2;
  print(x, ",");
}
var f = fun(x) {
  if (1) {
    var x = 4;
    print(x, ",");
  }
  ret x;
};
print(f(3), ",", x);
"""
        self.assert_ok(src, b"2,4,3,1")

    def test_while_per_iteration_scope_capture(self) -> None:
        src = """\
imp "sys";
imp "val";
var fns = vec();
var i = 0;
while (lt(i, 4)) {
  var captured = mul(i, 10);
  vpush(fns, fun() { ret captured; });
  i = add(i, 1);
}
var j = 0;
while (lt(j, vlen(fns))) {
  print(vget(fns, j)(), ",");
  j = add(j, 1);
}
"""
        self.assert_ok(src, b"0,10,20,30,")

    def test_recursion_and_mutual_recursion(self) -> None:
        src = """\
imp "sys";
imp "val";
var fact = fun(n) {
  if (le(n, 1)) { ret 1; }
  ret mul(n, fact(sub(n, 1)));
};
var is_even = fun(n) {
  if (eq(n, 0)) { ret 1; }
  ret is_odd(sub(n, 1));
};
var is_odd = fun(n) {
  if (eq(n, 0)) { ret 0; }
  ret is_even(sub(n, 1));
};
print(fact(6), ",", is_even(10), ",", is_odd(10), ",", is_odd(11));
"""
        self.assert_ok(src, b"720,1,0,1")

    def test_call_and_return_errors(self) -> None:
        cases = [
            "var x = 1; x();",
            'var s = "a"; s();',
            'imp "val"; vec()();',
            "var f = fun(a, b) { ret a; }; f(1);",
            "var f = fun(a) { ret a; }; f(1, 2);",
            "var f = fun() { var x = 1; }; f();",  # falls off end without ret
            'imp "val"; add(1);',  # variadic min 2
            'imp "val"; eq(1);',
            'imp "val"; eq(1, 2, 3);',
        ]
        for code in cases:
            with self.subTest(code=code):
                self.assert_err(code + "\n")


# ---------------------------------------------------------------------------
# 10. Modules & Imports
# ---------------------------------------------------------------------------


class TestModulesAndImports(IttyTestCase):
    def test_dfs_post_order_and_single_execution(self) -> None:
        # Graph:
        #   main -> a, b, ./a.ity (duplicate via normalized path)
        #   a -> c, d
        #   b -> c
        # Expected execution order: c, d, a, b, main
        files = {
            "main.ity": (
                'imp "sys";\n'
                'imp a_ "a.ity";\n'
                'imp b_ "b.ity";\n'
                'imp a2_ "./sub/../a.ity";\n'
                'print("main");\n'
            ),
            "a.ity": (
                'imp "sys";\n'
                'imp "c.ity";\n'
                'imp "d.ity";\n'
                'print("a,");\n'
            ),
            "b.ity": (
                'imp "sys";\n'
                'imp "./c.ity";\n'
                'print("b,");\n'
            ),
            "c.ity": 'imp "sys";\nprint("c,");\n',
            "d.ity": 'imp "sys";\nprint("d,");\n',
        }
        self.assert_ok(files, b"c,d,a,b,main")

    def test_import_cycles_error(self) -> None:
        # Self cycle
        self.assert_err({"main.ity": 'imp "main.ity";\n'}, require_empty_stdout=True)
        # 2-cycle
        self.assert_err(
            {
                "main.ity": 'imp "a.ity";\n',
                "a.ity": 'imp "main.ity";\n',
            },
            require_empty_stdout=True,
        )
        # 3-cycle
        self.assert_err(
            {
                "main.ity": 'imp "a.ity";\n',
                "a.ity": 'imp "b.ity";\n',
                "b.ity": 'imp "a.ity";\n',
            },
            require_empty_stdout=True,
        )

    def test_prefixing_duplicate_imports_and_first_wins(self) -> None:
        files = {
            "main.ity": (
                'imp s_ "sys";\n'
                'imp v_ "val";\n'
                'imp "a.ity";\n'
                'imp "b.ity";\n'
                'imp b_ "b.ity";\n'
                's_print(x, ",", b_x, ",", v_add(x, b_x));\n'
            ),
            "a.ity": "var x = 10;\n",
            "b.ity": "var x = 25;\n",
        }
        self.assert_ok(files, b"10,25,35")

    def test_non_transitivity_and_reexport(self) -> None:
        # A cannot see C directly
        files_err = {
            "main.ity": 'imp "sys";\nimp "b.ity";\nprint(c_val);\n',
            "b.ity": 'imp "c.ity";\n',
            "c.ity": "var c_val = 99;\n",
        }
        self.assert_err(files_err)

        # B re-exports C's symbol
        files_ok = {
            "main.ity": 'imp "sys";\nimp "b.ity";\nprint(re_c);\n',
            "b.ity": 'imp "c.ity";\nvar re_c = c_val;\n',
            "c.ity": "var c_val = 99;\n",
        }
        self.assert_ok(files_ok, b"99")

    def test_privacy_and_live_bindings(self) -> None:
        files = {
            "main.ity": (
                'imp "sys";\n'
                'imp "counter.ity";\n'
                'var _secret = 999;\n'  # allowed: counter's _secret is private
                'print(pub, ",", bump(), ",", pub, ",", _secret);\n'
            ),
            "counter.ity": (
                'imp "val";\n'
                "var _secret = 10;\n"
                "var pub = 1;\n"
                "var bump = fun() {\n"
                "  _secret = add(_secret, 1);\n"
                "  pub = add(pub, _secret);\n"
                "  ret _secret;\n"
                "};\n"
            ),
        }
        self.assert_ok(files, b"1,11,12,999")

        # Accessing private symbol from importing module (unprefixed or prefixed) is an error
        self.assert_err(
            {
                "main.ity": 'imp "sys";\nimp "m.ity";\nprint(_priv);\n',
                "m.ity": "var _priv = 1;\n",
            }
        )
        self.assert_err(
            {
                "main.ity": 'imp "sys";\nimp p_ "m.ity";\nprint(p__priv);\n',
                "m.ity": "var _priv = 1;\n",
            }
        )

    def test_read_only_imports_and_nested_shadowing(self) -> None:
        # Direct assignment to imported user binding -> error
        self.assert_err(
            {
                "main.ity": 'imp "m.ity";\nx = 2;\n',
                "m.ity": "var x = 1;\n",
            }
        )
        # Direct assignment to imported stdlib binding -> error
        self.assert_err('imp "sys";\nprint = 1;\n')

        # Mutating vector inside imported binding & shadowing in nested scope -> valid
        files = {
            "main.ity": (
                'imp "sys";\n'
                'imp "val";\n'
                'imp "m.ity";\n'
                "vpush(shared_vec, 42);\n"
                "if (1) {\n"
                "  var x = 10;\n"
                "  x = 20;\n"
                '  print(x, ",");\n'
                "}\n"
                'print(x, ",", vget(shared_vec, 0));\n'
            ),
            "m.ity": 'imp "val";\nvar x = 1;\nvar shared_vec = vec();\n',
        }
        self.assert_ok(files, b"20,1,42")

    def test_module_scope_import_collision_errors(self) -> None:
        # Unprefixed collision with user module
        self.assert_err(
            {
                "main.ity": 'imp "m.ity";\nvar x = 2;\n',
                "m.ity": "var x = 1;\n",
            }
        )
        # Prefixed collision with user module
        self.assert_err(
            {
                "main.ity": 'imp p_ "m.ity";\nvar p_x = 2;\n',
                "m.ity": "var x = 1;\n",
            }
        )
        # Collision with stdlib
        self.assert_err('imp "sys";\nvar print = 1;\n')

        # No collision when prefixed differently
        self.assert_ok(
            {
                "main.ity": 'imp "sys";\nimp p_ "m.ity";\nvar x = 2;\nprint(x, ",", p_x);\n',
                "m.ity": "var x = 1;\n",
            },
            b"2,1",
        )

    def test_missing_module_and_invalid_path(self) -> None:
        self.assert_err('imp "does_not_exist.ity";\n')
        self.assert_err('imp "bad\\x00path.ity";\n')


# ---------------------------------------------------------------------------
# 11. sys Module (argv, exit, print)
# ---------------------------------------------------------------------------


class TestSysModule(IttyTestCase):
    def test_print_and_return_value(self) -> None:
        src = """\
imp "sys";
var r = print("a", 1, "b\\x00c");
print("|", r);
"""
        self.assert_ok(src, b"a1b\x00c|0")
        self.assert_err('imp "sys"; print();\n')

    def test_exit_codes_and_early_termination(self) -> None:
        src = """\
imp "sys";
print("before");
exit(42);
print("after");
"""
        self.assert_ok(src, b"before", expected_code=42)
        self.assert_ok('imp "sys"; exit(0); print("nope");\n', b"", expected_code=0)
        self.assert_err('imp "sys"; exit();\n')
        self.assert_err('imp "sys"; exit("0");\n')

    def test_argv_contents_and_shared_mutability(self) -> None:
        src = """\
imp "sys";
imp "val";
var a1 = argv();
var a2 = argv();
print(eq(a1, a2), ",", vlen(a1), ",", vget(a1, 1), ",", vget(a1, 2), ";");
sset(vget(a1, 1), 0, 88);
vpush(a1, "extra");
print(vget(argv(), 1), ",", vlen(argv()), ",", vget(argv(), 3), ";");
print(vget(a1, 0));
"""
        proc, entry_path = self.run_itty(src, args=["hello", "world"])
        self.assertEqual(proc.returncode, 0, f"stderr={proc.stderr!r}")
        prefix = b"1,3,hello,world;Xello,4,extra;"
        self.assertTrue(
            proc.stdout.startswith(prefix),
            f"Unexpected stdout: {proc.stdout!r}",
        )
        arg0 = proc.stdout[len(prefix) :].decode("cp437")
        self.assertTrue(os.path.isabs(arg0), f"argv()[0] is not absolute: {arg0!r}")
        self.assertTrue(
            arg0.endswith("main.ity"), f"argv()[0] does not end with main.ity: {arg0!r}"
        )

        # Wrong arity
        self.assert_err('imp "sys"; argv(0);\n')


if __name__ == "__main__":
    ITTY_CMD = _resolve_cmd_from_env()
    # Extract optional --cmd "..." flag before passing remaining args to unittest
    remaining: list[str] = [sys.argv[0]]
    idx = 1
    while idx < len(sys.argv):
        if sys.argv[idx] == "--cmd" and idx + 1 < len(sys.argv):
            ITTY_CMD = shlex.split(sys.argv[idx + 1], posix=(os.name != "nt"))
            idx += 2
        elif sys.argv[idx].startswith("--cmd="):
            ITTY_CMD = shlex.split(sys.argv[idx][6:], posix=(os.name != "nt"))
            idx += 1
        else:
            remaining.append(sys.argv[idx])
            idx += 1
    unittest.main(argv=remaining)
