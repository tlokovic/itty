#!/usr/bin/env python3
"""Conforming interpreter for the itty programming language."""

from __future__ import annotations

import errno
import os
import stat
import struct
import sys
import time
from dataclasses import dataclass
from typing import Any, Callable

INT31_MIN = -(1 << 30)
INT31_MAX = (1 << 30) - 1
INT31_MASK = (1 << 31) - 1
INT31_SIGN = 1 << 30

KEYWORDS = frozenset(
    {
        "imp",
        "fun",
        "var",
        "ret",
        "if",
        "else",
        "while",
        "for",
        "in",
        "by",
        "break",
        "continue",
        "true",
        "false",
        "null",
        "assert",
    }
)

_UNINIT = object()


ERR_LOAD = 1
ERR_LEX = 2
ERR_SYNTAX = 3
ERR_NAME = 4
ERR_TYPE = 5
ERR_CALL = 6
ERR_DOMAIN = 7
ERR_RESOURCE = 8
ERR_FAIL = 9


class IttyError(Exception):
    """Any language-level lexical, syntactic, static, or runtime error."""

    def __init__(self, message: str, code: int = ERR_LOAD) -> None:
        super().__init__(message)
        self.code = code


class _ReturnSignal(Exception):
    """Internal control-flow signal for `ret expr;`."""

    __slots__ = ("value",)

    def __init__(self, value: Any) -> None:
        self.value = value


class _BreakSignal(Exception):
    """Internal control-flow signal for `break;`."""


class _ContinueSignal(Exception):
    """Internal control-flow signal for `continue;`."""


# ---------------------------------------------------------------------------
# Lexer
# ---------------------------------------------------------------------------


@dataclass(slots=True)
class Token:
    kind: str  # keyword, 'id', 'int', 'str', '(', ')', '{', '}', ',', ';', '=', 'EOF'
    value: Any
    line: int
    col: int


_SIMPLE_ESCAPES = {
    0x22: 0x22,  # \"
    0x5C: 0x5C,  # \\
    ord("n"): 0x0A,
    ord("r"): 0x0D,
    ord("t"): 0x09,
    ord("b"): 0x08,
}

_PUNCT = {
    ord("("): "(",
    ord(")"): ")",
    ord("["): "[",
    ord("]"): "]",
    ord("{"): "{",
    ord("}"): "}",
    ord(","): ",",
    ord(";"): ";",
    ord("+"): "+",
    ord("-"): "-",
    ord("*"): "*",
    ord("%"): "%",
}


def _hex_val(b: int) -> int:
    if 0x30 <= b <= 0x39:  # '0'..'9'
        return b - 0x30
    if 0x41 <= b <= 0x46:  # 'A'..'F'
        return b - 0x41 + 10
    if 0x61 <= b <= 0x66:  # 'a'..'f'
        return b - 0x61 + 10
    return -1


def _is_letter(b: int) -> bool:
    return (0x41 <= b <= 0x5A) or (0x61 <= b <= 0x7A) or b == 0x5F


def _is_digit(b: int) -> bool:
    return 0x30 <= b <= 0x39


def tokenize(src: bytes, filename: str) -> list[Token]:
    tokens: list[Token] = []
    n = len(src)
    i = 0
    line = 1
    col = 1

    while i < n:
        b = src[i]

        # Allowed whitespace: 0x09 (TAB), 0x0A (LF), 0x0D (CR), 0x20 (SPACE)
        if b == 0x20 or b == 0x09 or b == 0x0D:
            i += 1
            col += 1
            continue
        if b == 0x0A:
            i += 1
            line += 1
            col = 1
            continue

        # Line comment "//" or division operator "/"
        if b == 0x2F:  # '/'
            if i + 1 < n and src[i + 1] == 0x2F:
                i += 2
                col += 2
                while i < n and src[i] != 0x0A:
                    i += 1
                    col += 1
                continue
            tokens.append(Token("/", "/", line, col))
            i += 1
            col += 1
            continue

        # Outside strings and comments, only printable ASCII (0x21..0x7E) allowed
        if not (0x21 <= b <= 0x7E):
            raise IttyError(
                f"{filename}:{line}:{col}: illegal source byte 0x{b:02x}",
                ERR_LEX,
            )

        # Two-char / ambiguous operators: .., ., ==, =, !=, !, <=, <, >=, >, &&, ||
        if b == 0x2E:  # '.'
            if i + 1 < n and src[i + 1] == 0x2E:
                tokens.append(Token("..", "..", line, col))
                i += 2
                col += 2
            else:
                tokens.append(Token(".", ".", line, col))
                i += 1
                col += 1
            continue
        if b == 0x3D:  # '='
            if i + 1 < n and src[i + 1] == 0x3D:
                tokens.append(Token("==", "==", line, col))
                i += 2
                col += 2
            else:
                tokens.append(Token("=", "=", line, col))
                i += 1
                col += 1
            continue
        if b == 0x21:  # '!'
            if i + 1 < n and src[i + 1] == 0x3D:
                tokens.append(Token("!=", "!=", line, col))
                i += 2
                col += 2
            else:
                tokens.append(Token("!", "!", line, col))
                i += 1
                col += 1
            continue
        if b == 0x3C:  # '<'
            if i + 1 < n and src[i + 1] == 0x3D:
                tokens.append(Token("<=", "<=", line, col))
                i += 2
                col += 2
            else:
                tokens.append(Token("<", "<", line, col))
                i += 1
                col += 1
            continue
        if b == 0x3E:  # '>'
            if i + 1 < n and src[i + 1] == 0x3D:
                tokens.append(Token(">=", ">=", line, col))
                i += 2
                col += 2
            else:
                tokens.append(Token(">", ">", line, col))
                i += 1
                col += 1
            continue
        if b == 0x26:  # '&'
            if i + 1 < n and src[i + 1] == 0x26:
                tokens.append(Token("&&", "&&", line, col))
                i += 2
                col += 2
                continue
            raise IttyError(f"{filename}:{line}:{col}: unexpected character '&'", ERR_LEX)
        if b == 0x7C:  # '|'
            if i + 1 < n and src[i + 1] == 0x7C:
                tokens.append(Token("||", "||", line, col))
                i += 2
                col += 2
                continue
            raise IttyError(f"{filename}:{line}:{col}: unexpected character '|'", ERR_LEX)

        # Punctuation
        punct = _PUNCT.get(b)
        if punct is not None:
            tokens.append(Token(punct, punct, line, col))
            i += 1
            col += 1
            continue

        # String literal
        if b == 0x22:  # '"'
            start_line, start_col = line, col
            i += 1
            col += 1
            buf = bytearray()
            closed = False
            while i < n:
                ch = src[i]
                if ch == 0x22:  # closing '"'
                    i += 1
                    col += 1
                    closed = True
                    break
                if ch == 0x0A or ch == 0x0D:
                    raise IttyError(
                        f"{filename}:{line}:{col}: unescaped newline/CR in string literal",
                        ERR_LEX,
                    )
                if ch == 0x5C:  # '\'
                    i += 1
                    col += 1
                    if i >= n:
                        raise IttyError(
                            f"{filename}:{line}:{col}: unterminated escape sequence",
                            ERR_LEX,
                        )
                    esc = src[i]
                    simple = _SIMPLE_ESCAPES.get(esc)
                    if simple is not None:
                        buf.append(simple)
                        i += 1
                        col += 1
                    elif esc == ord("x"):
                        if i + 2 >= n:
                            raise IttyError(
                                f"{filename}:{line}:{col}: incomplete \\x escape sequence",
                                ERR_LEX,
                            )
                        h1 = _hex_val(src[i + 1])
                        h2 = _hex_val(src[i + 2])
                        if h1 < 0 or h2 < 0:
                            raise IttyError(
                                f"{filename}:{line}:{col}: invalid hex escape sequence",
                                ERR_LEX,
                            )
                        buf.append((h1 << 4) | h2)
                        i += 3
                        col += 3
                    else:
                        raise IttyError(
                            f"{filename}:{line}:{col}: invalid escape sequence",
                            ERR_LEX,
                        )
                else:
                    buf.append(ch)
                    i += 1
                    col += 1
            if not closed:
                raise IttyError(
                    f"{filename}:{start_line}:{start_col}: unterminated string literal",
                    ERR_LEX,
                )
            tokens.append(Token("str", bytes(buf), start_line, start_col))
            continue

        # Integer literal: dec, 0x hex, or 0b binary (with optional single '_' between digits)
        if _is_digit(b):
            start_col = col
            base = 10
            if b == 0x30 and i + 1 < n and src[i + 1] in (0x78, 0x58, 0x62, 0x42):
                base = 16 if src[i + 1] in (0x78, 0x58) else 2
                i += 2
                col += 2

            num = 0
            digits = 0
            prev_us = False
            while i < n:
                ch = src[i]
                if ch == 0x5F:  # '_'
                    if digits == 0 or prev_us:
                        raise IttyError(
                            f"{filename}:{line}:{col}: invalid '_' in integer literal",
                            ERR_LEX,
                        )
                    prev_us = True
                    i += 1
                    col += 1
                    continue
                if 0x30 <= ch <= 0x39:
                    d = ch - 0x30
                elif base == 16 and 0x61 <= ch <= 0x66:
                    d = ch - 0x61 + 10
                elif base == 16 and 0x41 <= ch <= 0x46:
                    d = ch - 0x41 + 10
                else:
                    break
                if d >= base:
                    raise IttyError(
                        f"{filename}:{line}:{col}: invalid digit in base-{base} literal",
                        ERR_LEX,
                    )
                num = num * base + d
                if num > -INT31_MIN:
                    raise IttyError(
                        f"{filename}:{line}:{start_col}: integer literal out of 31-bit signed range",
                        ERR_LEX,
                    )
                digits += 1
                prev_us = False
                i += 1
                col += 1

            if digits == 0 or prev_us or (base != 10 and i < n and _is_letter(src[i])):
                raise IttyError(
                    f"{filename}:{line}:{start_col}: malformed integer literal",
                    ERR_LEX,
                )
            tokens.append(Token("int", num, line, start_col))
            continue

        # Identifier or keyword
        if _is_letter(b):
            start_i = i
            start_col = col
            i += 1
            col += 1
            while i < n and (_is_letter(src[i]) or _is_digit(src[i])):
                i += 1
                col += 1
            text = src[start_i:i].decode("ascii")
            if text in KEYWORDS:
                tokens.append(Token(text, text, line, start_col))
            else:
                tokens.append(Token("id", text, line, start_col))
            continue

        raise IttyError(
            f"{filename}:{line}:{col}: unexpected character {chr(b)!r}",
            ERR_LEX,
        )

    tokens.append(Token("EOF", None, line, col))
    return tokens


# ---------------------------------------------------------------------------
# AST & Parser
# ---------------------------------------------------------------------------


@dataclass(slots=True)
class ImportNode:
    alias: str | None
    path_bytes: bytes
    line: int
    col: int


@dataclass(slots=True)
class Block:
    stmts: list[Any]
    var_names: list[str]


@dataclass(slots=True)
class ModuleAST:
    filename: str
    imports: list[ImportNode]
    body: Block


@dataclass(slots=True)
class VarStmt:
    name: str
    expr: Any
    line: int
    col: int


@dataclass(slots=True)
class AssignStmt:
    name: str
    expr: Any
    line: int
    col: int


@dataclass(slots=True)
class IndexAssignStmt:
    target: Any
    index: Any
    expr: Any
    line: int
    col: int


@dataclass(slots=True)
class DotAssignStmt:
    target: Any
    field: str
    expr: Any
    line: int
    col: int


@dataclass(slots=True)
class RetStmt:
    expr: Any
    line: int
    col: int


@dataclass(slots=True)
class IfStmt:
    cond: Any
    then_block: Block
    else_block: Block | None
    line: int
    col: int


@dataclass(slots=True)
class WhileStmt:
    cond: Any
    body: Block
    line: int
    col: int


@dataclass(slots=True)
class ForRangeStmt:
    var_name: str
    start: Any
    end: Any
    step: Any | None
    body: Block
    line: int
    col: int


@dataclass(slots=True)
class ForIterStmt:
    var1: str
    var2: str | None
    iterable: Any
    body: Block
    line: int
    col: int


@dataclass(slots=True)
class BreakStmt:
    line: int
    col: int


@dataclass(slots=True)
class ContinueStmt:
    line: int
    col: int


@dataclass(slots=True)
class AssertStmt:
    cond: Any
    msg_args: list[Any]
    line: int
    col: int


@dataclass(slots=True)
class ExprStmt:
    expr: Any


@dataclass(slots=True)
class IdExpr:
    name: str
    line: int
    col: int
    parenthesized: bool = False


@dataclass(slots=True)
class IntExpr:
    value: int


@dataclass(slots=True)
class BoolExpr:
    value: bool


@dataclass(slots=True)
class NullExpr:
    pass


@dataclass(slots=True)
class StrExpr:
    data: bytes


@dataclass(slots=True)
class CallExpr:
    callee: Any
    args: list[Any]
    line: int
    col: int


@dataclass(slots=True)
class IndexExpr:
    target: Any
    index: Any
    line: int
    col: int
    parenthesized: bool = False


@dataclass(slots=True)
class DotExpr:
    target: Any
    field: str
    line: int
    col: int
    parenthesized: bool = False


@dataclass(slots=True)
class UnaryExpr:
    op: str
    operand: Any
    line: int
    col: int


@dataclass(slots=True)
class BinExpr:
    op: str
    left: Any
    right: Any
    line: int
    col: int


@dataclass(slots=True)
class FunExpr:
    params: list[str]
    body: Block
    line: int
    col: int


class Parser:
    def __init__(self, tokens: list[Token], filename: str) -> None:
        self.tokens = tokens
        self.filename = filename
        self.pos = 0
        self.loop_depth = 0

    def peek(self, offset: int = 0) -> Token:
        idx = self.pos + offset
        if idx >= len(self.tokens):
            return self.tokens[-1]
        return self.tokens[idx]

    def advance(self) -> Token:
        tok = self.tokens[self.pos]
        if self.pos < len(self.tokens) - 1:
            self.pos += 1
        return tok

    def expect(self, kind: str) -> Token:
        tok = self.peek()
        if tok.kind != kind:
            raise IttyError(
                f"{self.filename}:{tok.line}:{tok.col}: expected {kind!r}, got {tok.kind!r}",
                ERR_SYNTAX,
            )
        return self.advance()

    def parse_file(self) -> ModuleAST:
        imports: list[ImportNode] = []
        while self.peek().kind == "imp":
            imports.append(self.parse_import())
        stmts, var_names = self.parse_stmts(stop_kind="EOF", in_fun=False)
        self.expect("EOF")
        return ModuleAST(self.filename, imports, Block(stmts, var_names))

    def parse_import(self) -> ImportNode:
        imp_tok = self.expect("imp")
        alias: str | None = None
        if self.peek().kind == "id":
            alias = self.advance().value
        path_tok = self.expect("str")
        self.expect(";")
        return ImportNode(alias, path_tok.value, imp_tok.line, imp_tok.col)

    def parse_stmts(
        self,
        stop_kind: str,
        in_fun: bool,
        initial_decls: list[str] | None = None,
    ) -> tuple[list[Any], list[str]]:
        stmts: list[Any] = []
        seen: set[str] = set(initial_decls) if initial_decls else set()
        var_names: list[str] = []

        while self.peek().kind != stop_kind:
            if self.peek().kind == "EOF":
                tok = self.peek()
                raise IttyError(
                    f"{self.filename}:{tok.line}:{tok.col}: unexpected EOF, expected {stop_kind!r}",
                    ERR_SYNTAX,
                )
            stmt = self.parse_stmt(in_fun=in_fun)
            if isinstance(stmt, VarStmt):
                if stmt.name in seen:
                    raise IttyError(
                        f"{self.filename}:{stmt.line}:{stmt.col}: duplicate declaration of '{stmt.name}' in same scope",
                        ERR_NAME,
                    )
                seen.add(stmt.name)
                var_names.append(stmt.name)
            stmts.append(stmt)
        return stmts, var_names

    def parse_stmt(self, in_fun: bool) -> Any:
        tok = self.peek()
        kind = tok.kind
        if kind == "var":
            self.advance()
            name_tok = self.expect("id")
            self.expect("=")
            expr = self.parse_expr()
            self.expect(";")
            return VarStmt(name_tok.value, expr, name_tok.line, name_tok.col)
        if kind == "ret":
            if not in_fun:
                raise IttyError(
                    f"{self.filename}:{tok.line}:{tok.col}: 'ret' statement is prohibited outside a function",
                    ERR_CALL,
                )
            self.advance()
            if self.peek().kind == ";":
                self.advance()
                return RetStmt(NullExpr(), tok.line, tok.col)
            expr = self.parse_expr()
            self.expect(";")
            return RetStmt(expr, tok.line, tok.col)
        if kind == "if":
            self.advance()
            self.expect("(")
            cond = self.parse_expr()
            self.expect(")")
            self.expect("{")
            then_stmts, then_vars = self.parse_stmts("}", in_fun=in_fun)
            self.expect("}")
            else_block: Block | None = None
            if self.peek().kind == "else":
                self.advance()
                if self.peek().kind == "if":
                    nested_if = self.parse_stmt(in_fun=in_fun)
                    else_block = Block([nested_if], [])
                else:
                    self.expect("{")
                    else_stmts, else_vars = self.parse_stmts("}", in_fun=in_fun)
                    self.expect("}")
                    else_block = Block(else_stmts, else_vars)
            return IfStmt(cond, Block(then_stmts, then_vars), else_block, tok.line, tok.col)
        if kind == "while":
            self.advance()
            self.expect("(")
            cond = self.parse_expr()
            self.expect(")")
            self.expect("{")
            self.loop_depth += 1
            try:
                body_stmts, body_vars = self.parse_stmts("}", in_fun=in_fun)
            finally:
                self.loop_depth -= 1
            self.expect("}")
            return WhileStmt(cond, Block(body_stmts, body_vars), tok.line, tok.col)
        if kind == "for":
            self.advance()
            self.expect("(")
            v1_tok = self.expect("id")
            v2_tok: Token | None = None
            if self.peek().kind == ",":
                self.advance()
                v2_tok = self.expect("id")
                if v2_tok.value == v1_tok.value:
                    raise IttyError(
                        f"{self.filename}:{v2_tok.line}:{v2_tok.col}: duplicate loop variable '{v2_tok.value}'",
                        ERR_NAME,
                    )
            self.expect("in")
            first_expr = self.parse_expr()
            if v2_tok is None and self.peek().kind == "..":
                self.advance()
                end_expr = self.parse_expr()
                step_expr: Any | None = None
                if self.peek().kind == "by":
                    self.advance()
                    step_expr = self.parse_expr()
                self.expect(")")
                self.expect("{")
                self.loop_depth += 1
                try:
                    body_stmts, body_vars = self.parse_stmts(
                        "}", in_fun=in_fun, initial_decls=[v1_tok.value]
                    )
                finally:
                    self.loop_depth -= 1
                self.expect("}")
                return ForRangeStmt(
                    v1_tok.value,
                    first_expr,
                    end_expr,
                    step_expr,
                    Block(body_stmts, body_vars),
                    tok.line,
                    tok.col,
                )
            self.expect(")")
            self.expect("{")
            init_decls = [v1_tok.value] if v2_tok is None else [v1_tok.value, v2_tok.value]
            self.loop_depth += 1
            try:
                body_stmts, body_vars = self.parse_stmts(
                    "}", in_fun=in_fun, initial_decls=init_decls
                )
            finally:
                self.loop_depth -= 1
            self.expect("}")
            return ForIterStmt(
                v1_tok.value,
                v2_tok.value if v2_tok is not None else None,
                first_expr,
                Block(body_stmts, body_vars),
                tok.line,
                tok.col,
            )
        if kind == "break":
            if self.loop_depth == 0:
                raise IttyError(
                    f"{self.filename}:{tok.line}:{tok.col}: 'break' outside loop",
                    ERR_SYNTAX,
                )
            self.advance()
            self.expect(";")
            return BreakStmt(tok.line, tok.col)
        if kind == "continue":
            if self.loop_depth == 0:
                raise IttyError(
                    f"{self.filename}:{tok.line}:{tok.col}: 'continue' outside loop",
                    ERR_SYNTAX,
                )
            self.advance()
            self.expect(";")
            return ContinueStmt(tok.line, tok.col)
        if kind == "assert":
            self.advance()
            self.expect("(")
            cond = self.parse_expr()
            msg_args: list[Any] = []
            while self.peek().kind == ",":
                self.advance()
                msg_args.append(self.parse_expr())
            self.expect(")")
            self.expect(";")
            return AssertStmt(cond, msg_args, tok.line, tok.col)
        if kind == "id" and self.peek(1).kind == "=":
            name_tok = self.advance()
            self.advance()  # '='
            expr = self.parse_expr()
            self.expect(";")
            return AssignStmt(name_tok.value, expr, name_tok.line, name_tok.col)
        # Expression statement, indexed assignment, or dot assignment
        expr = self.parse_expr()
        if self.peek().kind == "=":
            eq_tok = self.advance()
            if isinstance(expr, IndexExpr) and not expr.parenthesized:
                rhs = self.parse_expr()
                self.expect(";")
                return IndexAssignStmt(expr.target, expr.index, rhs, eq_tok.line, eq_tok.col)
            if isinstance(expr, DotExpr) and not expr.parenthesized:
                rhs = self.parse_expr()
                self.expect(";")
                return DotAssignStmt(expr.target, expr.field, rhs, eq_tok.line, eq_tok.col)
            raise IttyError(
                f"{self.filename}:{eq_tok.line}:{eq_tok.col}: invalid assignment target",
                ERR_SYNTAX,
            )
        self.expect(";")
        return ExprStmt(expr)

    def parse_expr(self) -> Any:
        return self.parse_or()

    def parse_or(self) -> Any:
        expr = self.parse_and()
        while self.peek().kind == "||":
            op = self.advance()
            right = self.parse_and()
            expr = BinExpr("||", expr, right, op.line, op.col)
        return expr

    def parse_and(self) -> Any:
        expr = self.parse_eq()
        while self.peek().kind == "&&":
            op = self.advance()
            right = self.parse_eq()
            expr = BinExpr("&&", expr, right, op.line, op.col)
        return expr

    def parse_eq(self) -> Any:
        expr = self.parse_cmp()
        while self.peek().kind in ("==", "!="):
            op = self.advance()
            right = self.parse_cmp()
            expr = BinExpr(op.kind, expr, right, op.line, op.col)
        return expr

    def parse_cmp(self) -> Any:
        expr = self.parse_add()
        while self.peek().kind in ("<", "<=", ">", ">="):
            op = self.advance()
            right = self.parse_add()
            expr = BinExpr(op.kind, expr, right, op.line, op.col)
        return expr

    def parse_add(self) -> Any:
        expr = self.parse_mul()
        while self.peek().kind in ("+", "-"):
            op = self.advance()
            right = self.parse_mul()
            expr = BinExpr(op.kind, expr, right, op.line, op.col)
        return expr

    def parse_mul(self) -> Any:
        expr = self.parse_unary()
        while self.peek().kind in ("*", "/", "%"):
            op = self.advance()
            right = self.parse_unary()
            expr = BinExpr(op.kind, expr, right, op.line, op.col)
        return expr

    def parse_unary(self) -> Any:
        tok = self.peek()
        if tok.kind == "-":
            self.advance()
            nxt = self.peek()
            if nxt.kind == "int" and nxt.value == -INT31_MIN:
                self.advance()
                return IntExpr(INT31_MIN)
            return UnaryExpr("-", self.parse_unary(), tok.line, tok.col)
        if tok.kind == "!":
            self.advance()
            return UnaryExpr("!", self.parse_unary(), tok.line, tok.col)
        return self.parse_postfix()

    def parse_postfix(self) -> Any:
        expr = self.parse_primary()
        while True:
            tok = self.peek()
            if tok.kind == "(":
                lparen = self.advance()
                args: list[Any] = []
                if self.peek().kind != ")":
                    args.append(self.parse_expr())
                    while self.peek().kind == ",":
                        self.advance()
                        args.append(self.parse_expr())
                self.expect(")")
                expr = CallExpr(expr, args, lparen.line, lparen.col)
            elif tok.kind == "[":
                lbrack = self.advance()
                idx = self.parse_expr()
                self.expect("]")
                expr = IndexExpr(expr, idx, lbrack.line, lbrack.col)
            elif tok.kind == ".":
                dot_tok = self.advance()
                field_tok = self.expect("id")
                expr = DotExpr(expr, field_tok.value, dot_tok.line, dot_tok.col)
            else:
                break
        return expr

    def parse_primary(self) -> Any:
        tok = self.peek()
        if tok.kind == "(":
            self.advance()
            expr = self.parse_expr()
            self.expect(")")
            if isinstance(expr, (IndexExpr, DotExpr, IdExpr)):
                expr.parenthesized = True
            return expr
        if tok.kind == "id":
            self.advance()
            return IdExpr(tok.value, tok.line, tok.col)
        if tok.kind == "int":
            if tok.value > INT31_MAX:
                raise IttyError(
                    f"{self.filename}:{tok.line}:{tok.col}: integer literal out of 31-bit signed range",
                    ERR_LEX,
                )
            self.advance()
            return IntExpr(tok.value)
        if tok.kind == "str":
            self.advance()
            return StrExpr(tok.value)
        if tok.kind == "true":
            self.advance()
            return BoolExpr(True)
        if tok.kind == "false":
            self.advance()
            return BoolExpr(False)
        if tok.kind == "null":
            self.advance()
            return NullExpr()
        if tok.kind == "fun":
            self.advance()
            self.expect("(")
            params: list[str] = []
            param_set: set[str] = set()
            if self.peek().kind != ")":
                p = self.expect("id")
                params.append(p.value)
                param_set.add(p.value)
                while self.peek().kind == ",":
                    self.advance()
                    p = self.expect("id")
                    if p.value in param_set:
                        raise IttyError(
                            f"{self.filename}:{p.line}:{p.col}: duplicate parameter '{p.value}'",
                            ERR_NAME,
                        )
                    params.append(p.value)
                    param_set.add(p.value)
            self.expect(")")
            self.expect("{")
            saved_loop_depth = self.loop_depth
            self.loop_depth = 0
            try:
                body_stmts, body_vars = self.parse_stmts(
                    "}", in_fun=True, initial_decls=params
                )
            finally:
                self.loop_depth = saved_loop_depth
            self.expect("}")
            return FunExpr(params, Block(body_stmts, body_vars), tok.line, tok.col)
        raise IttyError(
            f"{self.filename}:{tok.line}:{tok.col}: unexpected token {tok.kind!r} in expression",
            ERR_SYNTAX,
        )


# ---------------------------------------------------------------------------
# Runtime Values & Environments
# ---------------------------------------------------------------------------


class Env:
    __slots__ = ("slots", "parent", "imports", "aliases")

    def __init__(
        self,
        slots: dict[str, Any],
        parent: Env | None,
        imports: dict[str, tuple[Env, str]] | None = None,
        aliases: dict[str, Env] | None = None,
    ) -> None:
        self.slots = slots
        self.parent = parent
        self.imports = imports
        self.aliases = aliases

    def lookup_alias(self, name: str) -> Env | None:
        e: Env | None = self
        while e is not None:
            if name in e.slots:
                return None
            if e.aliases is not None and name in e.aliases:
                return e.aliases[name]
            e = e.parent
        return None

    def get(self, name: str) -> Any:
        e: Env | None = self
        while e is not None:
            if name in e.slots:
                val = e.slots[name]
                if val is _UNINIT:
                    raise IttyError(f"use of uninitialized variable '{name}'", ERR_NAME)
                return val
            if e.imports is not None and name in e.imports:
                target_env, orig_name = e.imports[name]
                val = target_env.slots[orig_name]
                if val is _UNINIT:
                    raise IttyError(
                        f"use of uninitialized imported variable '{name}'", ERR_NAME
                    )
                return val
            if e.aliases is not None and name in e.aliases:
                raise IttyError(
                    f"module alias '{name}' cannot be used as a value", ERR_NAME
                )
            e = e.parent
        raise IttyError(f"undeclared identifier '{name}'", ERR_NAME)

    def set(self, name: str, value: Any) -> None:
        e: Env | None = self
        while e is not None:
            if name in e.slots:
                if e.slots[name] is _UNINIT:
                    raise IttyError(
                        f"assignment to uninitialized variable '{name}'", ERR_NAME
                    )
                e.slots[name] = value
                return
            if e.imports is not None and name in e.imports:
                raise IttyError(
                    f"cannot assign to imported binding '{name}'", ERR_NAME
                )
            if e.aliases is not None and name in e.aliases:
                raise IttyError(
                    f"cannot assign to module alias '{name}'", ERR_NAME
                )
            e = e.parent
        raise IttyError(f"undeclared identifier '{name}'", ERR_NAME)

    def init(self, name: str, value: Any) -> None:
        self.slots[name] = value


class Closure:
    __slots__ = ("params", "body", "env")

    def __init__(self, params: list[str], body: Block, env: Env) -> None:
        self.params = params
        self.body = body
        self.env = env


class BuiltinFun:
    __slots__ = ("name", "fn")

    def __init__(self, name: str, fn: Callable[[list[Any]], Any]) -> None:
        self.name = name
        self.fn = fn


# ---------------------------------------------------------------------------
# Standard Library Helpers & Implementation
# ---------------------------------------------------------------------------


def _check_arity(name: str, args: list[Any], expected: int) -> None:
    if len(args) != expected:
        raise IttyError(
            f"{name}() expects {expected} argument(s), got {len(args)}", ERR_CALL
        )


def _check_min_arity(name: str, args: list[Any], minimum: int) -> None:
    if len(args) < minimum:
        raise IttyError(
            f"{name}() expects at least {minimum} argument(s), got {len(args)}",
            ERR_CALL,
        )


def _expect_bool(name: str, val: Any) -> bool:
    if type(val) is not bool:
        raise IttyError(f"{name}() expects a boolean argument", ERR_TYPE)
    return val


def _expect_int(name: str, val: Any) -> int:
    if type(val) is not int:
        raise IttyError(f"{name}() expects an integer argument", ERR_TYPE)
    return val


def _expect_str(name: str, val: Any) -> bytearray:
    if type(val) is not bytearray:
        raise IttyError(f"{name}() expects a string argument", ERR_TYPE)
    return val


def _expect_vec(name: str, val: Any) -> list[Any]:
    if type(val) is not list:
        raise IttyError(f"{name}() expects a vector argument", ERR_TYPE)
    return val


def _expect_map(name: str, val: Any) -> dict[Any, Any]:
    if type(val) is not dict:
        raise IttyError(f"{name}() expects a map argument", ERR_TYPE)
    return val


class _RefKey:
    __slots__ = ("obj",)

    def __init__(self, obj: Any) -> None:
        self.obj = obj

    def __hash__(self) -> int:
        return id(self.obj)

    def __eq__(self, other: object) -> bool:
        return type(other) is _RefKey and self.obj is other.obj


def _map_key(name: str, val: Any) -> tuple[int, Any]:
    t = type(val)
    if t is int:
        return (0, val)
    if t is bytearray:
        return (1, bytes(val))
    if t is list or t is dict:
        return (2, _RefKey(val))
    raise IttyError(f"{name}() expects an int, string, vec, or map key", ERR_TYPE)


def _unwrap_map_key(raw_k: tuple[int, Any]) -> Any:
    kind, raw = raw_k
    if kind == 0:
        return raw
    if kind == 1:
        return bytearray(raw)
    return raw.obj


def _check_i31(val: int, op: str) -> int:
    if val < INT31_MIN or val > INT31_MAX:
        raise IttyError(f"31-bit signed integer overflow in {op}()", ERR_DOMAIN)
    return val


def _to_i31(val: int) -> int:
    val &= INT31_MASK
    return val - (1 << 31) if (val & INT31_SIGN) else val


def _trunc_div(a: int, b: int) -> int:
    q = abs(a) // abs(b)
    if (a < 0) ^ (b < 0):
        q = -q
    return q


def _format_value(val: Any) -> bytes:
    if val is None:
        return b"null"
    t = type(val)
    if t is bool:
        return b"true" if val else b"false"
    if t is int:
        return str(val).encode("ascii")
    if t is bytearray:
        return bytes(val)
    if t is list:
        return b"<vec>"
    if t is dict:
        return b"<map>"
    return b"<fun>"


def _eq_values(a: Any, b: Any) -> bool:
    ta = type(a)
    if ta is not type(b):
        return False
    if a is None:
        return True
    if ta is bool:
        return a is b
    if ta is int:
        return a == b
    if ta is bytearray:
        return a == b
    if ta is list or ta is dict:
        return a is b
    # Function objects (Closure or BuiltinFun) never compare equal
    return False


def build_std_module(argv_vec: list[bytearray]) -> Env:
    # Process & I/O
    def fn_argv(args: list[Any]) -> Any:
        _check_arity("argv", args, 0)
        return argv_vec

    def fn_exit(args: list[Any]) -> Any:
        _check_arity("exit", args, 1)
        code = _expect_int("exit", args[0])
        sys.stdout.buffer.flush()
        sys.exit(code)

    def fn_fail(args: list[Any]) -> Any:
        out = bytearray()
        for a in args:
            out.extend(_format_value(a))
        msg = out.decode("cp437", errors="replace")
        raise IttyError(msg if msg else "ERR_FAIL", ERR_FAIL)

    def fn_print(args: list[Any]) -> Any:
        _check_min_arity("print", args, 1)
        out = bytearray()
        for a in args:
            out.extend(_format_value(a))
        sys.stdout.buffer.write(out)
        sys.stdout.buffer.flush()
        return None

    # Type predicates
    def fn_isnull(args: list[Any]) -> Any:
        _check_arity("isnull", args, 1)
        return args[0] is None

    def fn_isbool(args: list[Any]) -> Any:
        _check_arity("isbool", args, 1)
        return type(args[0]) is bool

    def fn_isint(args: list[Any]) -> Any:
        _check_arity("isint", args, 1)
        return type(args[0]) is int

    def fn_isstr(args: list[Any]) -> Any:
        _check_arity("isstr", args, 1)
        return type(args[0]) is bytearray

    def fn_isvec(args: list[Any]) -> Any:
        _check_arity("isvec", args, 1)
        return type(args[0]) is list

    def fn_ismap(args: list[Any]) -> Any:
        _check_arity("ismap", args, 1)
        return type(args[0]) is dict

    def fn_isfun(args: list[Any]) -> Any:
        _check_arity("isfun", args, 1)
        return isinstance(args[0], (Closure, BuiltinFun))

    # Math & bitwise
    def fn_muldiv(args: list[Any]) -> Any:
        _check_arity("muldiv", args, 3)
        a = _expect_int("muldiv", args[0])
        b = _expect_int("muldiv", args[1])
        c = _expect_int("muldiv", args[2])
        if c == 0:
            raise IttyError("division by zero in muldiv()", ERR_DOMAIN)
        q = _trunc_div(a * b, c)
        return _check_i31(q, "muldiv")

    def fn_band(args: list[Any]) -> Any:
        _check_min_arity("band", args, 2)
        acc = _expect_int("band", args[0]) & INT31_MASK
        for a in args[1:]:
            acc &= _expect_int("band", a) & INT31_MASK
        return _to_i31(acc)

    def fn_bor(args: list[Any]) -> Any:
        _check_min_arity("bor", args, 2)
        acc = _expect_int("bor", args[0]) & INT31_MASK
        for a in args[1:]:
            acc |= _expect_int("bor", a) & INT31_MASK
        return _to_i31(acc)

    def fn_bxor(args: list[Any]) -> Any:
        _check_min_arity("bxor", args, 2)
        acc = _expect_int("bxor", args[0]) & INT31_MASK
        for a in args[1:]:
            acc ^= _expect_int("bxor", a) & INT31_MASK
        return _to_i31(acc)

    def fn_bnot(args: list[Any]) -> Any:
        _check_arity("bnot", args, 1)
        return _to_i31(~_expect_int("bnot", args[0]))

    def fn_shl(args: list[Any]) -> Any:
        _check_arity("shl", args, 2)
        a = _expect_int("shl", args[0])
        n = _expect_int("shl", args[1])
        if n < 0 or n > 30:
            raise IttyError(
                f"shift count {n} out of range 0..30 in shl()", ERR_DOMAIN
            )
        return _to_i31((a & INT31_MASK) << n)

    def fn_shr_s(args: list[Any]) -> Any:
        _check_arity("shr_s", args, 2)
        a = _expect_int("shr_s", args[0])
        n = _expect_int("shr_s", args[1])
        if n < 0 or n > 30:
            raise IttyError(
                f"shift count {n} out of range 0..30 in shr_s()", ERR_DOMAIN
            )
        return a >> n

    def fn_shr_u(args: list[Any]) -> Any:
        _check_arity("shr_u", args, 2)
        a = _expect_int("shr_u", args[0])
        n = _expect_int("shr_u", args[1])
        if n < 0 or n > 30:
            raise IttyError(
                f"shift count {n} out of range 0..30 in shr_u()", ERR_DOMAIN
            )
        return _to_i31((a & INT31_MASK) >> n)

    # Strings
    def fn_str(args: list[Any]) -> Any:
        _check_arity("str", args, 2)
        length = _expect_int("str", args[0])
        byte_val = _expect_int("str", args[1])
        if length < 0:
            raise IttyError("negative length in str()", ERR_DOMAIN)
        return bytearray(bytes([byte_val & 0xFF]) * length)

    def fn_slen(args: list[Any]) -> Any:
        _check_arity("slen", args, 1)
        s = _expect_str("slen", args[0])
        if len(s) > INT31_MAX:
            raise IttyError("string length exceeds 31-bit signed integer limit", ERR_RESOURCE)
        return len(s)

    def fn_spush(args: list[Any]) -> Any:
        _check_arity("spush", args, 2)
        s = _expect_str("spush", args[0])
        byte_val = _expect_int("spush", args[1])
        s.append(byte_val & 0xFF)
        return None

    def fn_spop(args: list[Any]) -> Any:
        _check_arity("spop", args, 1)
        s = _expect_str("spop", args[0])
        if len(s) == 0:
            raise IttyError("spop() on empty string", ERR_DOMAIN)
        return s.pop()

    def fn_sreserve(args: list[Any]) -> Any:
        _check_arity("sreserve", args, 2)
        _expect_str("sreserve", args[0])
        cap = _expect_int("sreserve", args[1])
        if cap < 0:
            raise IttyError("sreserve() capacity cannot be negative", ERR_DOMAIN)
        return None

    def fn_sclear(args: list[Any]) -> Any:
        _check_arity("sclear", args, 1)
        s = _expect_str("sclear", args[0])
        s.clear()
        return None

    def fn_scat(args: list[Any]) -> Any:
        _check_min_arity("scat", args, 1)
        out = bytearray()
        for a in args:
            out.extend(_expect_str("scat", a))
        return out

    def fn_fmt(args: list[Any]) -> Any:
        _check_min_arity("fmt", args, 1)
        out = bytearray()
        for a in args:
            out.extend(_format_value(a))
        return out

    # Vectors
    def fn_vec(args: list[Any]) -> Any:
        return list(args)

    def fn_vlen(args: list[Any]) -> Any:
        _check_arity("vlen", args, 1)
        v = _expect_vec("vlen", args[0])
        if len(v) > INT31_MAX:
            raise IttyError("vector length exceeds 31-bit signed integer limit", ERR_RESOURCE)
        return len(v)

    def fn_vpush(args: list[Any]) -> Any:
        _check_arity("vpush", args, 2)
        v = _expect_vec("vpush", args[0])
        v.append(args[1])
        return None

    def fn_vpop(args: list[Any]) -> Any:
        _check_arity("vpop", args, 1)
        v = _expect_vec("vpop", args[0])
        if len(v) == 0:
            raise IttyError("vpop() on empty vector", ERR_DOMAIN)
        return v.pop()

    def fn_vreserve(args: list[Any]) -> Any:
        _check_arity("vreserve", args, 2)
        _expect_vec("vreserve", args[0])
        cap = _expect_int("vreserve", args[1])
        if cap < 0:
            raise IttyError("vreserve() capacity cannot be negative", ERR_DOMAIN)
        return None

    def fn_vclear(args: list[Any]) -> Any:
        _check_arity("vclear", args, 1)
        v = _expect_vec("vclear", args[0])
        v.clear()
        return None

    # Maps
    def fn_map(args: list[Any]) -> Any:
        if len(args) % 2 != 0:
            raise IttyError(
                f"map() expects an even number of arguments, got {len(args)}", ERR_CALL
            )
        m: dict[Any, Any] = {}
        for idx in range(0, len(args), 2):
            k = _map_key("map", args[idx])
            m[k] = args[idx + 1]
        return m

    def fn_mlen(args: list[Any]) -> Any:
        _check_arity("mlen", args, 1)
        m = _expect_map("mlen", args[0])
        if len(m) > INT31_MAX:
            raise IttyError("map length exceeds 31-bit signed integer limit", ERR_RESOURCE)
        return len(m)

    def fn_mhas(args: list[Any]) -> Any:
        _check_arity("mhas", args, 2)
        m = _expect_map("mhas", args[0])
        k = _map_key("mhas", args[1])
        return k in m

    def fn_mgetdef(args: list[Any]) -> Any:
        _check_arity("mgetdef", args, 3)
        m = _expect_map("mgetdef", args[0])
        k = _map_key("mgetdef", args[1])
        return m[k] if k in m else args[2]

    def fn_mdel(args: list[Any]) -> Any:
        _check_arity("mdel", args, 2)
        m = _expect_map("mdel", args[0])
        k = _map_key("mdel", args[1])
        if k in m:
            del m[k]
            return True
        return False

    def fn_mkeys(args: list[Any]) -> Any:
        _check_arity("mkeys", args, 1)
        m = _expect_map("mkeys", args[0])
        out: list[Any] = []
        for raw_k in m.keys():
            out.append(_unwrap_map_key(raw_k))
        return out

    fns = {
        "argv": fn_argv,
        "exit": fn_exit,
        "fail": fn_fail,
        "print": fn_print,
        "isnull": fn_isnull,
        "isbool": fn_isbool,
        "isint": fn_isint,
        "isstr": fn_isstr,
        "isvec": fn_isvec,
        "ismap": fn_ismap,
        "isfun": fn_isfun,
        "muldiv": fn_muldiv,
        "band": fn_band,
        "bor": fn_bor,
        "bxor": fn_bxor,
        "bnot": fn_bnot,
        "shl": fn_shl,
        "shr_s": fn_shr_s,
        "shr_u": fn_shr_u,
        "str": fn_str,
        "slen": fn_slen,
        "spush": fn_spush,
        "spop": fn_spop,
        "sreserve": fn_sreserve,
        "sclear": fn_sclear,
        "scat": fn_scat,
        "fmt": fn_fmt,
        "vec": fn_vec,
        "vlen": fn_vlen,
        "vpush": fn_vpush,
        "vpop": fn_vpop,
        "vreserve": fn_vreserve,
        "vclear": fn_vclear,
        "map": fn_map,
        "mlen": fn_mlen,
        "mhas": fn_mhas,
        "mgetdef": fn_mgetdef,
        "mdel": fn_mdel,
        "mkeys": fn_mkeys,
    }
    return Env({name: BuiltinFun(name, fn) for name, fn in fns.items()}, None)


def build_time_module() -> Env:
    start_ns = time.monotonic_ns()
    mask30 = 0x3FFF_FFFF

    def fn_ms(args: list[Any]) -> Any:
        _check_arity("ms", args, 0)
        return ((time.monotonic_ns() - start_ns) // 1_000_000) & mask30

    def fn_us(args: list[Any]) -> Any:
        _check_arity("us", args, 0)
        return ((time.monotonic_ns() - start_ns) // 1_000) & mask30

    def fn_elapsed(args: list[Any]) -> Any:
        _check_arity("elapsed", args, 2)
        now = _expect_int("elapsed", args[0])
        prev = _expect_int("elapsed", args[1])
        return (now - prev) & mask30

    def fn_sleep_ms(args: list[Any]) -> Any:
        _check_arity("sleep_ms", args, 1)
        ms = _expect_int("sleep_ms", args[0])
        if ms < 0:
            raise IttyError("sleep_ms() duration cannot be negative", ERR_DOMAIN)
        if ms > 0:
            time.sleep(ms / 1000.0)
        return None

    def fn_sleep_us(args: list[Any]) -> Any:
        _check_arity("sleep_us", args, 1)
        us = _expect_int("sleep_us", args[0])
        if us < 0:
            raise IttyError("sleep_us() duration cannot be negative", ERR_DOMAIN)
        if us > 0:
            time.sleep(us / 1_000_000.0)
        return None

    fns = {
        "ms": fn_ms,
        "us": fn_us,
        "elapsed": fn_elapsed,
        "sleep_ms": fn_sleep_ms,
        "sleep_us": fn_sleep_us,
    }
    return Env({name: BuiltinFun(name, fn) for name, fn in fns.items()}, None)


def build_rand_module() -> Env:
    mask32 = 0xFFFF_FFFF
    mask30 = 0x3FFF_FFFF

    def _validate_state(fn_name: str, val: Any) -> bytearray:
        buf = _expect_str(fn_name, val)
        if len(buf) != 16:
            raise IttyError(f"{fn_name}() state must be 16 bytes", ERR_DOMAIN)
        s0, s1, s2, s3 = struct.unpack("<4I", buf)
        if (s0 | s1 | s2 | s3) == 0:
            raise IttyError(f"{fn_name}() state cannot be all zeros", ERR_DOMAIN)
        return buf

    def _next_u32(buf: bytearray) -> int:
        s0, s1, s2, s3 = struct.unpack("<4I", buf)
        x = (s0 + s3) & mask32
        res = ((((x << 7) | (x >> 25)) & mask32) + s0) & mask32
        t = (s1 << 9) & mask32
        s2 ^= s0
        s3 ^= s1
        s1 ^= s2
        s0 ^= s3
        s2 ^= t
        s3 = ((s3 << 11) | (s3 >> 21)) & mask32
        struct.pack_into("<4I", buf, 0, s0, s1, s2, s3)
        return res

    def _range(buf: bytearray, lo: int, hi: int) -> int:
        span = hi - lo
        threshold = ((1 << 32) - span) % span
        while True:
            u = _next_u32(buf)
            if u >= threshold:
                return lo + (u % span)

    def fn_new(args: list[Any]) -> Any:
        _check_arity("new", args, 1)
        x = _expect_int("new", args[0]) & mask32
        words: list[int] = []
        for _ in range(4):
            x = (x + 0x9E37_79B9) & mask32
            z = ((x ^ (x >> 16)) * 0x85EB_CA6B) & mask32
            z = ((z ^ (z >> 13)) * 0xC2B2_AE35) & mask32
            words.append(z ^ (z >> 16))
        return bytearray(struct.pack("<4I", *words))

    def fn_entropy(args: list[Any]) -> Any:
        _check_arity("entropy", args, 0)
        return int.from_bytes(os.urandom(4), "little") & mask30

    def fn_next(args: list[Any]) -> Any:
        _check_arity("next", args, 1)
        buf = _validate_state("next", args[0])
        return _next_u32(buf) >> 2

    def fn_next_signed(args: list[Any]) -> Any:
        _check_arity("next_signed", args, 1)
        buf = _validate_state("next_signed", args[0])
        u = _next_u32(buf)
        return (u >> 1) - (1 << 31) if (u & 0x8000_0000) else (u >> 1)

    def fn_range(args: list[Any]) -> Any:
        _check_arity("range", args, 3)
        buf = _validate_state("range", args[0])
        lo = _expect_int("range", args[1])
        hi = _expect_int("range", args[2])
        if lo >= hi:
            raise IttyError("range() requires lo < hi", ERR_DOMAIN)
        return _range(buf, lo, hi)

    def fn_bool(args: list[Any]) -> Any:
        _check_arity("bool", args, 1)
        buf = _validate_state("bool", args[0])
        return (_next_u32(buf) >> 31) != 0

    def fn_pick(args: list[Any]) -> Any:
        _check_arity("pick", args, 2)
        buf = _validate_state("pick", args[0])
        v = _expect_vec("pick", args[1])
        if len(v) == 0:
            raise IttyError("pick() vector cannot be empty", ERR_DOMAIN)
        return v[_range(buf, 0, len(v))]

    def fn_shuffle(args: list[Any]) -> Any:
        _check_arity("shuffle", args, 2)
        buf = _validate_state("shuffle", args[0])
        v = _expect_vec("shuffle", args[1])
        for i in range(len(v) - 1, 0, -1):
            j = _range(buf, 0, i + 1)
            v[i], v[j] = v[j], v[i]
        return None

    fns = {
        "new": fn_new,
        "entropy": fn_entropy,
        "next": fn_next,
        "next_signed": fn_next_signed,
        "range": fn_range,
        "bool": fn_bool,
        "pick": fn_pick,
        "shuffle": fn_shuffle,
    }
    return Env({name: BuiltinFun(name, fn) for name, fn in fns.items()}, None)


def build_file_module() -> tuple[Env, Callable[[], None]]:
    SEEK_SET = 0
    SEEK_CUR = 1
    SEEK_END = 2

    OK = 0
    F_ERR_IO = -1
    F_ERR_NOT_FOUND = -2
    F_ERR_EXISTS = -3
    F_ERR_IS_DIR = -4
    F_ERR_NOT_DIR = -5
    F_ERR_NOT_EMPTY = -6
    F_ERR_NO_SPACE = -7
    F_ERR_READ_ONLY = -8
    F_ERR_NO_DEVICE = -9
    F_ERR_TOO_MANY = -10
    F_ERR_BUSY = -11
    F_ERR_BAD_FD = -12
    F_ERR_INVALID = -13

    err_strings = {
        OK: "ok",
        F_ERR_IO: "I/O error",
        F_ERR_NOT_FOUND: "not found",
        F_ERR_EXISTS: "already exists",
        F_ERR_IS_DIR: "is a directory",
        F_ERR_NOT_DIR: "not a directory",
        F_ERR_NOT_EMPTY: "directory not empty",
        F_ERR_NO_SPACE: "no space left",
        F_ERR_READ_ONLY: "read-only",
        F_ERR_NO_DEVICE: "no device",
        F_ERR_TOO_MANY: "too many open files",
        F_ERR_BUSY: "resource busy",
        F_ERR_BAD_FD: "bad file descriptor",
        F_ERR_INVALID: "invalid argument",
    }

    MAX_FDS = 16

    @dataclass
    class _FdSlot:
        gen: int = 1
        fh: Any = None
        fid: tuple[int, int] | None = None
        readonly: bool = False

    slots = [_FdSlot() for _ in range(MAX_FDS)]

    def close_all() -> None:
        for s in slots:
            if s.fh is not None:
                try:
                    s.fh.close()
                except OSError:
                    pass
                s.fh = None
                s.fid = None

    def _parse_path(raw: bytearray) -> str | None:
        if len(raw) == 0 or 0 in raw:
            return None
        try:
            return raw.decode("cp437")
        except Exception:
            return None

    def _map_oserror(exc: OSError) -> int:
        if isinstance(exc, FileNotFoundError):
            return F_ERR_NOT_FOUND
        if isinstance(exc, FileExistsError):
            return F_ERR_EXISTS
        if isinstance(exc, IsADirectoryError):
            return F_ERR_IS_DIR
        if isinstance(exc, NotADirectoryError):
            return F_ERR_NOT_DIR
        if isinstance(exc, PermissionError):
            return F_ERR_READ_ONLY
        if exc.errno == errno.ENOTEMPTY or getattr(exc, "winerror", None) == 145:
            return F_ERR_NOT_EMPTY
        if exc.errno == errno.ENOSPC:
            return F_ERR_NO_SPACE
        if exc.errno == errno.EROFS:
            return F_ERR_READ_ONLY
        if exc.errno == errno.EINVAL:
            return F_ERR_INVALID
        return F_ERR_IO

    def _lookup_fd(fd: int) -> tuple[int, _FdSlot] | None:
        if fd < 0:
            return None
        idx = fd & 0xF
        gen = fd >> 4
        slot = slots[idx]
        if slot.fh is None or slot.gen != gen:
            return None
        return idx, slot

    def _alloc_slot() -> int:
        for i, s in enumerate(slots):
            if s.fh is None:
                return i
        return -1

    def _has_open_fd(fid: tuple[int, int] | None, skip_idx: int = -1) -> bool:
        if fid is None:
            return False
        for i, s in enumerate(slots):
            if i != skip_idx and s.fh is not None and s.fid == fid:
                return True
        return False

    def fn_err_str(args: list[Any]) -> Any:
        _check_arity("err_str", args, 1)
        code = _expect_int("err_str", args[0])
        msg = err_strings.get(code, "unknown error")
        return bytearray(msg.encode("ascii"))

    def fn_open(args: list[Any]) -> Any:
        _check_arity("open", args, 1)
        p = _parse_path(_expect_str("open", args[0]))
        if p is None:
            return F_ERR_INVALID
        try:
            st = os.stat(p)
        except OSError as exc:
            return _map_oserror(exc)
        if stat.S_ISDIR(st.st_mode):
            return F_ERR_IS_DIR
        idx = _alloc_slot()
        if idx < 0:
            return F_ERR_TOO_MANY
        readonly = False
        try:
            fh = open(p, "r+b")
        except PermissionError:
            try:
                fh = open(p, "rb")
                readonly = True
            except OSError as exc:
                return _map_oserror(exc)
        except OSError as exc:
            return _map_oserror(exc)
        slot = slots[idx]
        slot.fh = fh
        slot.fid = (st.st_dev, st.st_ino)
        slot.readonly = readonly
        return (slot.gen << 4) | idx

    def fn_create(args: list[Any]) -> Any:
        _check_arity("create", args, 1)
        p = _parse_path(_expect_str("create", args[0]))
        if p is None:
            return F_ERR_INVALID
        if os.path.exists(p):
            return F_ERR_EXISTS
        idx = _alloc_slot()
        if idx < 0:
            return F_ERR_TOO_MANY
        try:
            fh = open(p, "x+b")
            st = os.fstat(fh.fileno())
        except OSError as exc:
            return _map_oserror(exc)
        slot = slots[idx]
        slot.fh = fh
        slot.fid = (st.st_dev, st.st_ino)
        slot.readonly = False
        return (slot.gen << 4) | idx

    def fn_close(args: list[Any]) -> Any:
        _check_arity("close", args, 1)
        fd = _expect_int("close", args[0])
        found = _lookup_fd(fd)
        if found is None:
            return F_ERR_BAD_FD
        _, slot = found
        try:
            slot.fh.close()
        except OSError:
            pass
        slot.fh = None
        slot.fid = None
        slot.readonly = False
        slot.gen = (slot.gen + 1) & 0x03FF_FFFF
        if slot.gen == 0:
            slot.gen = 1
        return OK

    def fn_read_into(args: list[Any]) -> Any:
        _check_arity("read_into", args, 3)
        fd = _expect_int("read_into", args[0])
        buf = _expect_str("read_into", args[1])
        max_len = _expect_int("read_into", args[2])
        if max_len < 0:
            raise IttyError("read_into() max_len cannot be negative", ERR_DOMAIN)
        found = _lookup_fd(fd)
        if found is None:
            return F_ERR_BAD_FD
        _, slot = found
        try:
            data = slot.fh.read(max_len)
        except OSError as exc:
            return _map_oserror(exc)
        buf[:] = data
        return len(data)

    def fn_write(args: list[Any]) -> Any:
        _check_arity("write", args, 2)
        fd = _expect_int("write", args[0])
        buf = _expect_str("write", args[1])
        found = _lookup_fd(fd)
        if found is None:
            return F_ERR_BAD_FD
        idx, slot = found
        if slot.readonly:
            return F_ERR_READ_ONLY
        if _has_open_fd(slot.fid, skip_idx=idx):
            return F_ERR_BUSY
        try:
            slot.fh.write(buf)
            slot.fh.flush()
        except OSError as exc:
            return _map_oserror(exc)
        return len(buf)

    def fn_seek(args: list[Any]) -> Any:
        _check_arity("seek", args, 3)
        fd = _expect_int("seek", args[0])
        off = _expect_int("seek", args[1])
        whence = _expect_int("seek", args[2])
        if whence not in (SEEK_SET, SEEK_CUR, SEEK_END):
            raise IttyError("seek() invalid whence", ERR_DOMAIN)
        found = _lookup_fd(fd)
        if found is None:
            return F_ERR_BAD_FD
        _, slot = found
        try:
            size = os.fstat(slot.fh.fileno()).st_size
            cur = slot.fh.tell()
            base = 0 if whence == SEEK_SET else (cur if whence == SEEK_CUR else size)
            target = base + off
            if target < 0:
                target = 0
            elif target > size:
                target = size
            slot.fh.seek(target, 0)
            return target
        except OSError as exc:
            return _map_oserror(exc)

    def fn_tell(args: list[Any]) -> Any:
        _check_arity("tell", args, 1)
        fd = _expect_int("tell", args[0])
        found = _lookup_fd(fd)
        if found is None:
            return F_ERR_BAD_FD
        _, slot = found
        try:
            return slot.fh.tell()
        except OSError as exc:
            return _map_oserror(exc)

    def fn_truncate(args: list[Any]) -> Any:
        _check_arity("truncate", args, 1)
        fd = _expect_int("truncate", args[0])
        found = _lookup_fd(fd)
        if found is None:
            return F_ERR_BAD_FD
        idx, slot = found
        if slot.readonly:
            return F_ERR_READ_ONLY
        if _has_open_fd(slot.fid, skip_idx=idx):
            return F_ERR_BUSY
        try:
            pos = slot.fh.tell()
            slot.fh.truncate(pos)
            slot.fh.flush()
            return OK
        except OSError as exc:
            return _map_oserror(exc)

    def fn_read_all(args: list[Any]) -> Any:
        _check_arity("read_all", args, 1)
        p = _parse_path(_expect_str("read_all", args[0]))
        if p is None:
            return F_ERR_INVALID
        try:
            st = os.stat(p)
        except OSError as exc:
            return _map_oserror(exc)
        if stat.S_ISDIR(st.st_mode):
            return F_ERR_IS_DIR
        try:
            with open(p, "rb") as fh:
                return bytearray(fh.read())
        except OSError as exc:
            return _map_oserror(exc)

    def fn_read_all_into(args: list[Any]) -> Any:
        _check_arity("read_all_into", args, 2)
        p = _parse_path(_expect_str("read_all_into", args[0]))
        buf = _expect_str("read_all_into", args[1])
        if p is None:
            return F_ERR_INVALID
        try:
            st = os.stat(p)
        except OSError as exc:
            return _map_oserror(exc)
        if stat.S_ISDIR(st.st_mode):
            return F_ERR_IS_DIR
        try:
            with open(p, "rb") as fh:
                data = fh.read()
        except OSError as exc:
            return _map_oserror(exc)
        buf[:] = data
        return len(data)

    def fn_write_all(args: list[Any]) -> Any:
        _check_arity("write_all", args, 2)
        p = _parse_path(_expect_str("write_all", args[0]))
        buf = _expect_str("write_all", args[1])
        if p is None:
            return F_ERR_INVALID
        try:
            st = os.stat(p)
        except FileNotFoundError:
            st = None
        except OSError as exc:
            return _map_oserror(exc)
        if st is not None:
            if stat.S_ISDIR(st.st_mode):
                return F_ERR_IS_DIR
            if _has_open_fd((st.st_dev, st.st_ino)):
                return F_ERR_BUSY
        try:
            with open(p, "wb") as fh:
                fh.write(buf)
                fh.flush()
            return OK
        except OSError as exc:
            return _map_oserror(exc)

    def fn_append_all(args: list[Any]) -> Any:
        _check_arity("append_all", args, 2)
        p = _parse_path(_expect_str("append_all", args[0]))
        buf = _expect_str("append_all", args[1])
        if p is None:
            return F_ERR_INVALID
        try:
            st = os.stat(p)
        except FileNotFoundError:
            st = None
        except OSError as exc:
            return _map_oserror(exc)
        if st is not None:
            if stat.S_ISDIR(st.st_mode):
                return F_ERR_IS_DIR
            if _has_open_fd((st.st_dev, st.st_ino)):
                return F_ERR_BUSY
        try:
            with open(p, "ab") as fh:
                fh.write(buf)
                fh.flush()
            return OK
        except OSError as exc:
            return _map_oserror(exc)

    def fn_stat(args: list[Any]) -> Any:
        _check_arity("stat", args, 1)
        p = _parse_path(_expect_str("stat", args[0]))
        if p is None:
            return F_ERR_INVALID
        try:
            st = os.stat(p)
        except OSError as exc:
            return _map_oserror(exc)
        is_dir = stat.S_ISDIR(st.st_mode)
        return {
            (1, b"is_dir"): is_dir,
            (1, b"size"): 0 if is_dir else st.st_size,
        }

    def fn_listdir(args: list[Any]) -> Any:
        _check_arity("listdir", args, 1)
        p = _parse_path(_expect_str("listdir", args[0]))
        if p is None:
            return F_ERR_INVALID
        try:
            st = os.stat(p)
        except OSError as exc:
            return _map_oserror(exc)
        if not stat.S_ISDIR(st.st_mode):
            return F_ERR_NOT_DIR
        try:
            names = os.listdir(p)
        except OSError as exc:
            return _map_oserror(exc)
        return [bytearray(n.encode("cp437", errors="replace")) for n in names]

    def fn_mkdir(args: list[Any]) -> Any:
        _check_arity("mkdir", args, 1)
        p = _parse_path(_expect_str("mkdir", args[0]))
        if p is None:
            return F_ERR_INVALID
        try:
            os.mkdir(p)
            return OK
        except OSError as exc:
            return _map_oserror(exc)

    def fn_remove(args: list[Any]) -> Any:
        _check_arity("remove", args, 1)
        p = _parse_path(_expect_str("remove", args[0]))
        if p is None or p == "/":
            return F_ERR_INVALID
        try:
            st = os.stat(p)
        except OSError as exc:
            return _map_oserror(exc)
        if stat.S_ISDIR(st.st_mode):
            try:
                os.rmdir(p)
                return OK
            except OSError as exc:
                return _map_oserror(exc)
        if _has_open_fd((st.st_dev, st.st_ino)):
            return F_ERR_BUSY
        try:
            os.remove(p)
            return OK
        except OSError as exc:
            return _map_oserror(exc)

    def fn_move(args: list[Any]) -> Any:
        _check_arity("move", args, 2)
        p_old = _parse_path(_expect_str("move", args[0]))
        p_new = _parse_path(_expect_str("move", args[1]))
        if p_old is None or p_new is None:
            return F_ERR_INVALID
        try:
            st_old = os.stat(p_old)
        except OSError as exc:
            return _map_oserror(exc)
        try:
            st_new = os.stat(p_new)
        except FileNotFoundError:
            st_new = None
        except OSError as exc:
            return _map_oserror(exc)
        if st_new is not None:
            if (st_old.st_dev, st_old.st_ino) == (st_new.st_dev, st_new.st_ino):
                return OK
            return F_ERR_EXISTS
        if not stat.S_ISDIR(st_old.st_mode) and _has_open_fd(
            (st_old.st_dev, st_old.st_ino)
        ):
            return F_ERR_BUSY
        try:
            os.rename(p_old, p_new)
            return OK
        except OSError as exc:
            return _map_oserror(exc)

    def fn_getcwd(args: list[Any]) -> Any:
        _check_arity("getcwd", args, 0)
        try:
            return bytearray(os.getcwd().encode("cp437", errors="replace"))
        except OSError as exc:
            return _map_oserror(exc)

    def fn_chdir(args: list[Any]) -> Any:
        _check_arity("chdir", args, 1)
        p = _parse_path(_expect_str("chdir", args[0]))
        if p is None:
            return F_ERR_INVALID
        try:
            st = os.stat(p)
        except OSError as exc:
            return _map_oserror(exc)
        if not stat.S_ISDIR(st.st_mode):
            return F_ERR_NOT_DIR
        try:
            os.chdir(p)
            return OK
        except OSError as exc:
            return _map_oserror(exc)

    exports: dict[str, Any] = {
        "SEEK_SET": SEEK_SET,
        "SEEK_CUR": SEEK_CUR,
        "SEEK_END": SEEK_END,
        "OK": OK,
        "ERR_IO": F_ERR_IO,
        "ERR_NOT_FOUND": F_ERR_NOT_FOUND,
        "ERR_EXISTS": F_ERR_EXISTS,
        "ERR_IS_DIR": F_ERR_IS_DIR,
        "ERR_NOT_DIR": F_ERR_NOT_DIR,
        "ERR_NOT_EMPTY": F_ERR_NOT_EMPTY,
        "ERR_NO_SPACE": F_ERR_NO_SPACE,
        "ERR_READ_ONLY": F_ERR_READ_ONLY,
        "ERR_NO_DEVICE": F_ERR_NO_DEVICE,
        "ERR_TOO_MANY": F_ERR_TOO_MANY,
        "ERR_BUSY": F_ERR_BUSY,
        "ERR_BAD_FD": F_ERR_BAD_FD,
        "ERR_INVALID": F_ERR_INVALID,
    }
    fns = {
        "err_str": fn_err_str,
        "open": fn_open,
        "create": fn_create,
        "close": fn_close,
        "read_into": fn_read_into,
        "write": fn_write,
        "seek": fn_seek,
        "tell": fn_tell,
        "truncate": fn_truncate,
        "read_all": fn_read_all,
        "read_all_into": fn_read_all_into,
        "write_all": fn_write_all,
        "append_all": fn_append_all,
        "stat": fn_stat,
        "listdir": fn_listdir,
        "mkdir": fn_mkdir,
        "remove": fn_remove,
        "move": fn_move,
        "getcwd": fn_getcwd,
        "chdir": fn_chdir,
    }
    for name, fn in fns.items():
        exports[name] = BuiltinFun(name, fn)
    return Env(exports, None), close_all


def build_opfuncs_module() -> Env:
    # Equality
    def fn_eq(args: list[Any]) -> Any:
        _check_arity("eq", args, 2)
        return _eq_values(args[0], args[1])

    def fn_ne(args: list[Any]) -> Any:
        _check_arity("ne", args, 2)
        return not _eq_values(args[0], args[1])

    # Boolean logic (all arguments must be bools; eager)
    def fn_and(args: list[Any]) -> Any:
        _check_min_arity("and", args, 2)
        res = True
        for a in args:
            if not _expect_bool("and", a):
                res = False
        return res

    def fn_or(args: list[Any]) -> Any:
        _check_min_arity("or", args, 2)
        res = False
        for a in args:
            if _expect_bool("or", a):
                res = True
        return res

    def fn_not(args: list[Any]) -> Any:
        _check_arity("not", args, 1)
        return not _expect_bool("not", args[0])

    # Integer arithmetic
    def fn_add(args: list[Any]) -> Any:
        _check_min_arity("add", args, 2)
        acc = _expect_int("add", args[0])
        for a in args[1:]:
            acc = _check_i31(acc + _expect_int("add", a), "add")
        return acc

    def fn_sub(args: list[Any]) -> Any:
        _check_min_arity("sub", args, 2)
        acc = _expect_int("sub", args[0])
        for a in args[1:]:
            acc = _check_i31(acc - _expect_int("sub", a), "sub")
        return acc

    def fn_mul(args: list[Any]) -> Any:
        _check_min_arity("mul", args, 2)
        acc = _expect_int("mul", args[0])
        for a in args[1:]:
            acc = _check_i31(acc * _expect_int("mul", a), "mul")
        return acc

    def fn_div(args: list[Any]) -> Any:
        _check_arity("div", args, 2)
        a = _expect_int("div", args[0])
        b = _expect_int("div", args[1])
        if b == 0:
            raise IttyError("division by zero in div()", ERR_DOMAIN)
        if a == INT31_MIN and b == -1:
            raise IttyError("31-bit signed integer overflow in div()", ERR_DOMAIN)
        return _trunc_div(a, b)

    def fn_mod(args: list[Any]) -> Any:
        _check_arity("mod", args, 2)
        a = _expect_int("mod", args[0])
        b = _expect_int("mod", args[1])
        if b == 0:
            raise IttyError("modulo by zero in mod()", ERR_DOMAIN)
        if a == INT31_MIN and b == -1:
            return 0
        q = _trunc_div(a, b)
        return a - q * b

    def fn_neg(args: list[Any]) -> Any:
        _check_arity("neg", args, 1)
        a = _expect_int("neg", args[0])
        return _check_i31(-a, "neg")

    # Integer comparisons
    def fn_lt(args: list[Any]) -> Any:
        _check_arity("lt", args, 2)
        return _expect_int("lt", args[0]) < _expect_int("lt", args[1])

    def fn_le(args: list[Any]) -> Any:
        _check_arity("le", args, 2)
        return _expect_int("le", args[0]) <= _expect_int("le", args[1])

    def fn_gt(args: list[Any]) -> Any:
        _check_arity("gt", args, 2)
        return _expect_int("gt", args[0]) > _expect_int("gt", args[1])

    def fn_ge(args: list[Any]) -> Any:
        _check_arity("ge", args, 2)
        return _expect_int("ge", args[0]) >= _expect_int("ge", args[1])

    # Indexing
    def fn_sget(args: list[Any]) -> Any:
        _check_arity("sget", args, 2)
        s = _expect_str("sget", args[0])
        idx = _expect_int("sget", args[1])
        if idx < 0 or idx >= len(s):
            raise IttyError(
                f"string index {idx} out of bounds (len {len(s)})", ERR_DOMAIN
            )
        return s[idx]

    def fn_sset(args: list[Any]) -> Any:
        _check_arity("sset", args, 3)
        s = _expect_str("sset", args[0])
        idx = _expect_int("sset", args[1])
        byte_val = _expect_int("sset", args[2])
        if idx < 0 or idx >= len(s):
            raise IttyError(
                f"string index {idx} out of bounds (len {len(s)})", ERR_DOMAIN
            )
        s[idx] = byte_val & 0xFF
        return None

    def fn_vget(args: list[Any]) -> Any:
        _check_arity("vget", args, 2)
        v = _expect_vec("vget", args[0])
        idx = _expect_int("vget", args[1])
        if idx < 0 or idx >= len(v):
            raise IttyError(
                f"vector index {idx} out of bounds (len {len(v)})", ERR_DOMAIN
            )
        return v[idx]

    def fn_vset(args: list[Any]) -> Any:
        _check_arity("vset", args, 3)
        v = _expect_vec("vset", args[0])
        idx = _expect_int("vset", args[1])
        if idx < 0 or idx >= len(v):
            raise IttyError(
                f"vector index {idx} out of bounds (len {len(v)})", ERR_DOMAIN
            )
        v[idx] = args[2]
        return None

    def fn_mget(args: list[Any]) -> Any:
        _check_arity("mget", args, 2)
        m = _expect_map("mget", args[0])
        k = _map_key("mget", args[1])
        if k in m:
            return m[k]
        raise IttyError("key not found in mget()", ERR_DOMAIN)

    def fn_mset(args: list[Any]) -> Any:
        _check_arity("mset", args, 3)
        m = _expect_map("mset", args[0])
        k = _map_key("mset", args[1])
        m[k] = args[2]
        return None

    fns = {
        "eq": fn_eq,
        "ne": fn_ne,
        "and": fn_and,
        "or": fn_or,
        "not": fn_not,
        "add": fn_add,
        "sub": fn_sub,
        "mul": fn_mul,
        "div": fn_div,
        "mod": fn_mod,
        "neg": fn_neg,
        "lt": fn_lt,
        "le": fn_le,
        "gt": fn_gt,
        "ge": fn_ge,
        "sget": fn_sget,
        "sset": fn_sset,
        "vget": fn_vget,
        "vset": fn_vset,
        "mget": fn_mget,
        "mset": fn_mset,
    }
    return Env({name: BuiltinFun(name, fn) for name, fn in fns.items()}, None)


# ---------------------------------------------------------------------------
# Module Loading & Path Normalization
# ---------------------------------------------------------------------------


def _resolve_import_path(importer_abs: str, imp_path_bytes: bytes) -> str:
    try:
        imp_str = imp_path_bytes.decode("cp437")
    except Exception as exc:
        raise IttyError(f"invalid import path: {exc}") from exc

    if "\x00" in imp_str:
        raise IttyError("invalid import path containing NUL byte")

    importer_dir = os.path.dirname(importer_abs)
    return os.path.abspath(os.path.join(importer_dir, imp_str))


def _module_key(abs_path: str) -> str:
    return os.path.normcase(abs_path)


@dataclass(slots=True)
class LoadedModule:
    key: str
    host_path: str
    ast: ModuleAST
    # Resolved import targets: list of (prefix, target_key_or_stdlib_name)
    resolved_imports: list[tuple[str | None, Any]]


def load_module_graph(
    entry_abs: str, stdlib_names: frozenset[str]
) -> list[LoadedModule]:
    state: dict[str, str] = {}
    post_order: list[LoadedModule] = []

    def visit(abs_path: str) -> str:
        key = _module_key(abs_path)
        st = state.get(key)
        if st == "visited":
            return key
        if st == "visiting":
            raise IttyError(f"import cycle detected involving {abs_path}")

        state[key] = "visiting"
        try:
            with open(abs_path, "rb") as f:
                src = f.read()
        except OSError as exc:
            raise IttyError(f"cannot read module '{abs_path}': {exc}") from exc

        tokens = tokenize(src, abs_path)
        ast = Parser(tokens, abs_path).parse_file()

        resolved_imports: list[tuple[str | None, Any]] = []
        for imp in ast.imports:
            if imp.path_bytes in (b"std", b"opfuncs", b"time", b"file", b"rand"):
                mod_name = imp.path_bytes.decode("ascii")
                if mod_name in stdlib_names:
                    resolved_imports.append((imp.alias, mod_name))
                    continue
            target_abs = _resolve_import_path(abs_path, imp.path_bytes)
            target_key = visit(target_abs)
            resolved_imports.append((imp.alias, target_key))

        mod = LoadedModule(key, abs_path, ast, resolved_imports)
        state[key] = "visited"
        post_order.append(mod)
        return key

    visit(entry_abs)
    return post_order


# ---------------------------------------------------------------------------
# Evaluator
# ---------------------------------------------------------------------------


def eval_expr(node: Any, env: Env) -> Any:
    t = type(node)
    if t is IntExpr:
        return node.value
    if t is BoolExpr:
        return node.value
    if t is NullExpr:
        return None
    if t is StrExpr:
        # Fresh mutable string on every evaluation
        return bytearray(node.data)
    if t is IdExpr:
        return env.get(node.name)
    if t is UnaryExpr:
        if node.op == "-":
            v = _expect_int("-", eval_expr(node.operand, env))
            return _check_i31(-v, "-")
        return not _expect_bool("!", eval_expr(node.operand, env))
    if t is BinExpr:
        op = node.op
        if op == "&&":
            lv = _expect_bool("&&", eval_expr(node.left, env))
            if not lv:
                return False
            return _expect_bool("&&", eval_expr(node.right, env))
        if op == "||":
            lv = _expect_bool("||", eval_expr(node.left, env))
            if lv:
                return True
            return _expect_bool("||", eval_expr(node.right, env))
        lv = eval_expr(node.left, env)
        rv = eval_expr(node.right, env)
        if op == "==":
            return _eq_values(lv, rv)
        if op == "!=":
            return not _eq_values(lv, rv)
        a = _expect_int(op, lv)
        b = _expect_int(op, rv)
        if op == "+":
            return _check_i31(a + b, "+")
        if op == "-":
            return _check_i31(a - b, "-")
        if op == "*":
            return _check_i31(a * b, "*")
        if op == "/":
            if b == 0:
                raise IttyError("division by zero in /", ERR_DOMAIN)
            if a == INT31_MIN and b == -1:
                raise IttyError("31-bit signed integer overflow in /", ERR_DOMAIN)
            return _trunc_div(a, b)
        if op == "%":
            if b == 0:
                raise IttyError("modulo by zero in %", ERR_DOMAIN)
            if a == INT31_MIN and b == -1:
                return 0
            return a - _trunc_div(a, b) * b
        if op == "<":
            return a < b
        if op == "<=":
            return a <= b
        if op == ">":
            return a > b
        if op == ">=":
            return a >= b
        raise IttyError(f"internal error: unknown binop {op!r}")
    if t is FunExpr:
        return Closure(node.params, node.body, env)
    if t is IndexExpr:
        container = eval_expr(node.target, env)
        idx = eval_expr(node.index, env)
        ct = type(container)
        if ct is list:
            i = _expect_int("[]", idx)
            if i < 0 or i >= len(container):
                raise IttyError(
                    f"vector index {i} out of bounds (len {len(container)})", ERR_DOMAIN
                )
            return container[i]
        if ct is bytearray:
            i = _expect_int("[]", idx)
            if i < 0 or i >= len(container):
                raise IttyError(
                    f"string index {i} out of bounds (len {len(container)})", ERR_DOMAIN
                )
            return container[i]
        if ct is dict:
            k = _map_key("[]", idx)
            if k not in container:
                raise IttyError("key not found in map", ERR_DOMAIN)
            return container[k]
        raise IttyError("attempted to index a non-indexable value", ERR_TYPE)
    if t is DotExpr:
        if type(node.target) is IdExpr and not node.target.parenthesized:
            target_env = env.lookup_alias(node.target.name)
            if target_env is not None:
                field = node.field
                if field.startswith("_") or field not in target_env.slots:
                    raise IttyError(
                        f"module '{node.target.name}' has no public export '{field}'",
                        ERR_NAME,
                    )
                val = target_env.slots[field]
                if val is _UNINIT:
                    raise IttyError(
                        f"use of uninitialized exported variable '{node.target.name}.{field}'",
                        ERR_NAME,
                    )
                return val
        obj = eval_expr(node.target, env)
        if type(obj) is not dict:
            raise IttyError("attempted field access on a non-map value", ERR_TYPE)
        k = (1, node.field.encode("ascii"))
        if k not in obj:
            raise IttyError(f"field '{node.field}' not found in map", ERR_DOMAIN)
        return obj[k]
    if t is CallExpr:
        callee = eval_expr(node.callee, env)
        args = [eval_expr(a, env) for a in node.args]
        if type(callee) is BuiltinFun:
            return callee.fn(args)
        if type(callee) is Closure:
            if len(args) != len(callee.params):
                raise IttyError(
                    f"function expects {len(callee.params)} argument(s), got {len(args)}",
                    ERR_CALL,
                )
            slots: dict[str, Any] = {name: _UNINIT for name in callee.body.var_names}
            for pname, arg_val in zip(callee.params, args):
                slots[pname] = arg_val
            call_env = Env(slots, callee.env)
            try:
                exec_stmts(callee.body.stmts, call_env)
            except _ReturnSignal as ret:
                return ret.value
            return None
        raise IttyError("attempted to call a non-function value", ERR_TYPE)
    raise IttyError(f"internal error: unknown expr node {t}")


def exec_block(block: Block, parent_env: Env) -> None:
    slots = {name: _UNINIT for name in block.var_names}
    block_env = Env(slots, parent_env)
    exec_stmts(block.stmts, block_env)


def exec_stmts(stmts: list[Any], env: Env) -> None:
    for stmt in stmts:
        t = type(stmt)
        if t is VarStmt:
            val = eval_expr(stmt.expr, env)
            env.init(stmt.name, val)
        elif t is AssignStmt:
            val = eval_expr(stmt.expr, env)
            env.set(stmt.name, val)
        elif t is IndexAssignStmt:
            container = eval_expr(stmt.target, env)
            idx = eval_expr(stmt.index, env)
            val = eval_expr(stmt.expr, env)
            ct = type(container)
            if ct is list:
                i = _expect_int("[]=", idx)
                if i < 0 or i >= len(container):
                    raise IttyError(
                        f"vector index {i} out of bounds (len {len(container)})",
                        ERR_DOMAIN,
                    )
                container[i] = val
            elif ct is bytearray:
                i = _expect_int("[]=", idx)
                b = _expect_int("[]=", val)
                if i < 0 or i >= len(container):
                    raise IttyError(
                        f"string index {i} out of bounds (len {len(container)})",
                        ERR_DOMAIN,
                    )
                container[i] = b & 0xFF
            elif ct is dict:
                k = _map_key("[]=", idx)
                container[k] = val
            else:
                raise IttyError("attempted to index-assign a non-indexable value", ERR_TYPE)
        elif t is DotAssignStmt:
            if type(stmt.target) is IdExpr and not stmt.target.parenthesized:
                if env.lookup_alias(stmt.target.name) is not None:
                    raise IttyError(
                        f"cannot assign to module export '{stmt.target.name}.{stmt.field}'",
                        ERR_NAME,
                    )
            obj = eval_expr(stmt.target, env)
            val = eval_expr(stmt.expr, env)
            if type(obj) is not dict:
                raise IttyError(
                    "attempted field assignment on a non-map value", ERR_TYPE
                )
            obj[(1, stmt.field.encode("ascii"))] = val
        elif t is ExprStmt:
            eval_expr(stmt.expr, env)
        elif t is RetStmt:
            val = eval_expr(stmt.expr, env)
            raise _ReturnSignal(val)
        elif t is IfStmt:
            cond = eval_expr(stmt.cond, env)
            if type(cond) is not bool:
                raise IttyError("if condition must be a boolean", ERR_TYPE)
            if cond:
                exec_block(stmt.then_block, env)
            elif stmt.else_block is not None:
                exec_block(stmt.else_block, env)
        elif t is WhileStmt:
            while True:
                cond = eval_expr(stmt.cond, env)
                if type(cond) is not bool:
                    raise IttyError("while condition must be a boolean", ERR_TYPE)
                if not cond:
                    break
                # Fresh scope frame per iteration
                try:
                    exec_block(stmt.body, env)
                except _BreakSignal:
                    break
                except _ContinueSignal:
                    continue
        elif t is ForRangeStmt:
            cur = _expect_int("for", eval_expr(stmt.start, env))
            end = _expect_int("for", eval_expr(stmt.end, env))
            step = (
                _expect_int("for", eval_expr(stmt.step, env))
                if stmt.step is not None
                else 1
            )
            if step == 0:
                raise IttyError("for range step cannot be 0", ERR_DOMAIN)
            while (cur < end) if step > 0 else (cur > end):
                slots: dict[str, Any] = {name: _UNINIT for name in stmt.body.var_names}
                slots[stmt.var_name] = cur
                iter_env = Env(slots, env)
                try:
                    exec_stmts(stmt.body.stmts, iter_env)
                except _BreakSignal:
                    break
                except _ContinueSignal:
                    pass
                cur += step
        elif t is ForIterStmt:
            iterable = eval_expr(stmt.iterable, env)
            it_t = type(iterable)
            if it_t is list:
                idx = 0
                while idx < len(iterable):
                    val = iterable[idx]
                    slots = {name: _UNINIT for name in stmt.body.var_names}
                    if stmt.var2 is None:
                        slots[stmt.var1] = val
                    else:
                        slots[stmt.var1] = idx
                        slots[stmt.var2] = val
                    idx += 1
                    try:
                        exec_stmts(stmt.body.stmts, Env(slots, env))
                    except _BreakSignal:
                        break
                    except _ContinueSignal:
                        continue
            elif it_t is bytearray:
                idx = 0
                while idx < len(iterable):
                    val = iterable[idx]
                    slots = {name: _UNINIT for name in stmt.body.var_names}
                    if stmt.var2 is None:
                        slots[stmt.var1] = val
                    else:
                        slots[stmt.var1] = idx
                        slots[stmt.var2] = val
                    idx += 1
                    try:
                        exec_stmts(stmt.body.stmts, Env(slots, env))
                    except _BreakSignal:
                        break
                    except _ContinueSignal:
                        continue
            elif it_t is dict:
                for raw_k, val in list(iterable.items()):
                    slots = {name: _UNINIT for name in stmt.body.var_names}
                    if stmt.var2 is None:
                        slots[stmt.var1] = val
                    else:
                        slots[stmt.var1] = _unwrap_map_key(raw_k)
                        slots[stmt.var2] = val
                    try:
                        exec_stmts(stmt.body.stmts, Env(slots, env))
                    except _BreakSignal:
                        break
                    except _ContinueSignal:
                        continue
            elif it_t is Closure or it_t is BuiltinFun:
                if stmt.var2 is not None:
                    raise IttyError(
                        "2-variable for loop cannot iterate a function generator",
                        ERR_TYPE,
                    )
                while True:
                    if it_t is BuiltinFun:
                        val = iterable.fn([])
                    else:
                        if len(iterable.params) != 0:
                            raise IttyError(
                                f"function expects {len(iterable.params)} argument(s), got 0",
                                ERR_CALL,
                            )
                        cslots: dict[str, Any] = {
                            name: _UNINIT for name in iterable.body.var_names
                        }
                        try:
                            exec_stmts(iterable.body.stmts, Env(cslots, iterable.env))
                            val = None
                        except _ReturnSignal as ret:
                            val = ret.value
                    if val is None:
                        break
                    slots = {name: _UNINIT for name in stmt.body.var_names}
                    slots[stmt.var1] = val
                    try:
                        exec_stmts(stmt.body.stmts, Env(slots, env))
                    except _BreakSignal:
                        break
                    except _ContinueSignal:
                        continue
            else:
                raise IttyError("for target is not iterable", ERR_TYPE)
        elif t is BreakStmt:
            raise _BreakSignal()
        elif t is ContinueStmt:
            raise _ContinueSignal()
        elif t is AssertStmt:
            cond = _expect_bool("assert", eval_expr(stmt.cond, env))
            if not cond:
                out = bytearray()
                for a in stmt.msg_args:
                    out.extend(_format_value(eval_expr(a, env)))
                msg = out.decode("cp437", errors="replace")
                raise IttyError(msg if msg else "ERR_FAIL", ERR_FAIL)
        else:
            raise IttyError(f"internal error: unknown stmt node {t}")


# ---------------------------------------------------------------------------
# Program Execution
# ---------------------------------------------------------------------------


def run_program(entry_arg: str, extra_args: list[str]) -> int:
    entry_abs = os.path.abspath(entry_arg)
    argv_vec: list[bytearray] = [
        bytearray(entry_abs.encode("cp437", errors="replace"))
    ]
    for a in extra_args:
        argv_vec.append(bytearray(a.encode("cp437", errors="replace")))

    file_env, close_all_files = build_file_module()
    stdlib_envs: dict[str, Env] = {
        "std": build_std_module(argv_vec),
        "opfuncs": build_opfuncs_module(),
        "time": build_time_module(),
        "rand": build_rand_module(),
        "file": file_env,
    }

    # Phase 1: Load, lex, parse, and check cycles for entire module graph
    modules = load_module_graph(entry_abs, frozenset(stdlib_envs.keys()))

    # Phase 2: Build module environments & validate module-scope vs import collisions
    module_envs: dict[Any, Env] = {}
    for mod_name, env in stdlib_envs.items():
        module_envs[mod_name] = env

    # Pre-create user module environments with uninitialized slots
    for mod in modules:
        slots = {name: _UNINIT for name in mod.ast.body.var_names}
        module_envs[mod.key] = Env(slots, None, imports={}, aliases={})

    # Wire up direct imports (first matching unqualified import wins) and check collisions
    for mod in modules:
        mod_env = module_envs[mod.key]
        assert mod_env.imports is not None
        assert mod_env.aliases is not None
        local_vars = set(mod.ast.body.var_names)
        for alias, target_id in mod.resolved_imports:
            target_env = module_envs[target_id]
            if alias is not None:
                if alias in mod_env.aliases:
                    raise IttyError(
                        f"{mod.host_path}: duplicate module alias '{alias}'",
                        ERR_NAME,
                    )
                if alias in local_vars:
                    raise IttyError(
                        f"{mod.host_path}: module-level variable '{alias}' conflicts with module alias",
                        ERR_NAME,
                    )
                mod_env.aliases[alias] = target_env
            else:
                for orig_name in target_env.slots:
                    if orig_name.startswith("_"):
                        continue
                    if orig_name in local_vars:
                        raise IttyError(
                            f"{mod.host_path}: module-level variable '{orig_name}' conflicts with imported binding",
                            ERR_NAME,
                        )
                    if orig_name not in mod_env.imports:
                        mod_env.imports[orig_name] = (target_env, orig_name)
        for alias in mod_env.aliases:
            if alias in mod_env.imports:
                raise IttyError(
                    f"{mod.host_path}: module alias '{alias}' conflicts with imported binding",
                    ERR_NAME,
                )

    # Phase 3: Execute modules in DFS post-order
    try:
        for mod in modules:
            exec_stmts(mod.ast.body.stmts, module_envs[mod.key])
    finally:
        close_all_files()

    sys.stdout.buffer.flush()
    return 0


def main() -> None:
    sys.setrecursionlimit(20000)
    if len(sys.argv) < 2:
        sys.stderr.write("ERROR: usage: itty.py <entry.ity> [args...]\n")
        sys.exit(ERR_LOAD)
    try:
        code = run_program(sys.argv[1], sys.argv[2:])
    except IttyError as exc:
        sys.stderr.write(f"ERROR: {exc}\n")
        sys.exit(exc.code)
    except RecursionError:
        sys.stderr.write("ERROR: maximum recursion depth exceeded\n")
        sys.exit(ERR_RESOURCE)
    except MemoryError:
        sys.stderr.write("ERROR: out of memory\n")
        sys.exit(ERR_RESOURCE)
    sys.exit(code)


if __name__ == "__main__":
    main()
