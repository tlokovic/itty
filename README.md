# itty

Itty is a small, dynamically typed, garbage-collected programming language. This document specifies the language syntax, semantics, and runtime behavior for independent implementations, including at least a bare-metal RISC-V assembly interpreter and a Python interpreter.

## Example

The following example illustrates every syntactic construct in the language.

```code
imp "sys";
imp "val";
imp f_ "../foo.ity";

// Returns a closure that accumulates a running total
var make_summer = fun(step) {
  var total = 0;
  ret fun(items) {
    var i = 0;
    while (i < vlen(items)) {
      var val = items[i];
      if (val > 0) {
        total = total + val * step;
      } else {
        print("Skipping non-positive value\n");
      }
      i = i + 1;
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

var label = "Result:\x20";
print(scat(label, fmt(res), "\n")); // Prints "Result: 50"
```

## Value Types

Itty has five value types, all of which reside on the garbage-collected heap:

* **31-bit signed integers**, represented in two's complement (range `-1,073,741,824` to `1,073,741,823`). Signed arithmetic overflow and division or modulo by zero produce `ERR_DOMAIN`. Signed division and modulo (including `muldiv`) truncate toward zero, so the remainder has the same sign as the dividend. Bitwise operations operate directly on the 31-bit two's-complement bit pattern and do not overflow; shift counts must be in `0..30` (any value outside `0..30` produces `ERR_DOMAIN`).
* **Mutable heterogeneous vectors** containing arbitrary values, indexed from `0`. Accessing a negative index or an index greater than or equal to the vector's length produces `ERR_DOMAIN`.
* **Mutable strings**, which are raw byte arrays supporting all byte values (`0x00..0xFF`), including `0x00` as ordinary data, and interpreted as CP437 when used as text. Strings are indexed from `0`; accessing a negative index or an index greater than or equal to the string's length produces `ERR_DOMAIN`. An implementation may internally append a hidden trailing `0x00` byte to simplify interoperability with its host environment, but any such terminator is not part of the language specification or visible to Itty programs.
* **Mutable heterogeneous maps** associating **integer or string keys** with arbitrary values. Supplying any non-integer, non-string value (such as a vector, map, or function) as a map key produces `ERR_TYPE`. Map keys are matched by value equality (an integer key and a string key are never equal, e.g., `1` and `"1"` are distinct keys). Because strings are mutable, inserting a string key stores a snapshot of its byte contents at insertion time, so mutating the original string afterward does not affect the map's key; likewise, `mkeys()` returns newly allocated copies of string keys.
* **Function objects**, including user-defined closures and standard library functions.

Value equality (`eq`, `==`) compares integers by value, strings byte-for-byte by value, and vectors and maps by reference identity. Comparing values of different types, or comparing any function object (including two function objects), always returns `0`.

Evaluating a string literal behaves as if it allocates a fresh mutable string on each evaluation, so mutating the resulting string does not affect subsequent evaluations of the same literal. Implementations are free to use optimizations such as copy-on-write or static analysis provided they preserve this observable behavior.

## Execution and Error Model

Expression evaluation proceeds strictly from left to right. In a function call `callee(arg1, arg2, ...)`, the callee expression is evaluated first, followed by each argument expression in order.

All language-level errors—as well as runtime resource exhaustion such as out-of-memory, call-stack overflow, or exceeding implementation length limits—are immediate and fatal, terminating the process with a non-zero exit status corresponding to the error category below. Implementations may print unspecified diagnostic text to the console on error; if they do, each diagnostic line must begin with `ERROR:` (so automated test runners can ignore diagnostics on single-stream consoles).

| Code | Name | Description |
| :--- | :--- | :--- |
| `1` | `ERR_LOAD` | Missing or unreadable source file, invalid import path, import cycle, invalid CLI invocation. |
| `2` | `ERR_LEX` | Illegal source byte, invalid escape sequence, unterminated string or unescaped CR/LF in string, out-of-range integer literal, invalid token (such as stray `&` or `|`). |
| `3` | `ERR_SYNTAX` | Grammar violation (including `imp` after statements, unexpected tokens, missing `;`). |
| `4` | `ERR_NAME` | Undeclared identifier, reading or assigning an uninitialized variable, duplicate declaration or parameter in the same scope, module-scope collision with an imported binding, assigning to a read-only imported binding. |
| `5` | `ERR_TYPE` | Wrong argument type, non-integer condition in `if`/`while`, calling a non-function. |
| `6` | `ERR_CALL` | Wrong argument count, `ret` outside a function, falling off the end of a function without `ret`. |
| `7` | `ERR_DOMAIN` | 31-bit signed integer overflow, division or modulo by zero, shift count outside `0..30`, negative string length, out-of-bounds string or vector index, missing key in `m[k]` or 2-argument `mget`, `spop`/`vpop` on an empty string or vector. |
| `8` | `ERR_RESOURCE` | Out of memory, call-stack overflow, or exceeding implementation limits. |

Lexical and syntax errors (`ERR_LEX` and `ERR_SYNTAX`) in any reachable module must be rejected before execution of any module begins. For all other errors, an implementation must report the error no later than the point at which the erroneous condition is reached during execution, and is permitted to detect and report it earlier (for example, statically). A program containing a semantic error in unexecuted code is invalid, and implementations may either reject it statically or only if the code is reached. No guarantees are made about program behavior or side effects if the program eventually encounters an error.

## Control Flow & Operators

`if`, `while`, logical operators (`&&`, `||`, `!`), and standard library functions that perform boolean logic (`and`, `or`, `not`) accept only integers as logical inputs. Any non-zero integer is treated as true, and zero is treated as false. All predicate, comparison, equality, and logical operators/functions return strictly `0` for false and `1` for true.

Supplying a non-integer value to `if`, `while`, `&&`, `||`, `!`, arithmetic/comparison operators, or a function expecting a logical value produces `ERR_TYPE`.

Unlike the eager `and`/`or` functions in `val`, the `&&` and `||` operators **short-circuit**:
* `a && b` evaluates `a` (producing `ERR_TYPE` if not an integer). If `a` is `0`, it returns `0` without evaluating `b`; otherwise it evaluates `b` (producing `ERR_TYPE` if not an integer) and returns `1` if `b` is non-zero or `0` otherwise.
* `a || b` evaluates `a` (producing `ERR_TYPE` if not an integer). If `a` is non-zero, it returns `1` without evaluating `b`; otherwise it evaluates `b` (producing `ERR_TYPE` if not an integer) and returns `1` if `b` is non-zero or `0` otherwise.

Operator precedence from lowest to highest (all binary operators are left-associative and evaluate operands left-to-right):

| Precedence | Operators | Semantics |
| :--- | :--- | :--- |
| 1 (lowest) | `\|\|` | Short-circuit logical OR (integers only → `0` or `1`) |
| 2 | `&&` | Short-circuit logical AND (integers only → `0` or `1`) |
| 3 | `==`, `!=` | Value equality / inequality (same rules as `eq`/`ne` → `0` or `1`) |
| 4 | `<`, `<=`, `>`, `>=` | Signed 31-bit integer comparisons (integers only → `0` or `1`) |
| 5 | `+`, `-` | Signed 31-bit integer add / subtract (overflow → `ERR_DOMAIN`) |
| 6 | `*`, `/`, `%` | Signed 31-bit integer mul / truncating div / rem (overflow or div0 → `ERR_DOMAIN`) |
| 7 | unary `-`, `!` | Signed 31-bit negation (`-(-1073741824)` → `ERR_DOMAIN`), logical NOT |
| 8 (highest) | `expr(...)`, `expr[expr]`, `(expr)` | Function call, indexing, parenthesized grouping |

Indexing (`a[b]`) and indexed assignment (`a[b] = val;`) work on vectors, strings, and maps, evaluating strictly left-to-right (`a`, then `b`, then `val` for assignment):
* **Vectors:** `v[i]` behaves identically to `vget(v, i)`, and `v[i] = val;` behaves identically to `vset(v, i, val)` (`ERR_TYPE` if `i` is not an integer, `ERR_DOMAIN` if out of bounds).
* **Strings:** `s[i]` behaves identically to `sget(s, i)` (returning `0..255`), and `s[i] = byte;` behaves identically to `sset(s, i, byte)` (`ERR_TYPE` if `i` or `byte` is not an integer, `ERR_DOMAIN` if out of bounds).
* **Maps:** `m[k]` behaves identically to 2-argument `mget(m, k)` (`ERR_DOMAIN` if `k` is missing), and `m[k] = val;` behaves identically to `mset(m, k, val)` (`ERR_TYPE` if `k` is not an integer or string).
* Indexing any non-container value (such as an integer or function) produces `ERR_TYPE`. Indexed assignment is a statement form (like `id = expr;`), not an expression, and requires the left-hand side to be an unparenthesized index expression `a[b]`.

## Lexical Scoping and Environments

Functions (`fun` bodies), `if` and `else` blocks, and `while` loop bodies each introduce a nested lexical scope. Conceptually, each active lexical scope is represented by an internal heap-allocated environment frame that links to its enclosing scope frame.

All `var` declarations directly within a lexical scope exist as slots in that scope's frame from the moment the scope is entered, initially in an **uninitialized** state (function parameters are initialized with their argument values upon entry). Identifier resolution binds statically from the innermost lexical scope outward to the module scope (and then direct imports) to the nearest scope that declares the identifier.

When `var id = expr;` executes, `expr` is evaluated and the resulting value is stored into `id`'s slot in the current scope frame, marking it initialized. Reading or assigning to an uninitialized variable (including inside its own initializer, such as `var x = x;`) produces `ERR_NAME`.

When a `fun` expression is evaluated, it produces a closure that links to the innermost enclosing scope frame active at the point of evaluation, not at the call site. Because all declarations in a scope already have slots in its frame, a closure may reference variables declared later in the same or an enclosing scope, provided those declarations have been initialized before the closure accesses them:

```code
var f = fun() { print(j); ret 0; };
f(); // Error: j is not initialized yet.
var j = 7;
f(); // Valid: j is now initialized in the enclosing scope.
```

Recursive and mutually recursive functions follow the same rule: when `var f = fun(...) { ... f(...); ... };` executes, the `fun` expression evaluates first (capturing the enclosing frame that already contains `f`'s slot) and `f` is then initialized with the resulting closure, making `f` available whenever the closure is subsequently called.

Each iteration of a `while` loop behaves as if it allocates a fresh scope frame for the loop body. Consequently, closures created during different iterations of a loop capture distinct body frames and distinct instances of any variables declared inside the loop body. Implementations are free to reuse or elide scope frames (for example, when no closure can capture them) provided they preserve this observable behavior.

## Variable Bindings

* Redeclaring a variable with the same name as another declaration in the same lexical scope produces `ERR_NAME`.
* Nested scopes (including `fun` scopes—covering both parameters and body—`if`/`else` blocks, and `while` bodies) may shadow bindings from outer lexical scopes, module scope, and imported modules.
* Assignments (`id = expr;`) must resolve to an existing, initialized declaration in the current or an enclosing lexical scope; assigning to an undeclared or uninitialized identifier produces `ERR_NAME`.
* Imported bindings are live, read-only references to the exporting module's declarations. Assigning to an identifier that resolves to an imported module's declaration produces `ERR_NAME`, though the exporting module itself may still reassign its own variables (and importing modules observe the updated values). Mutable values referenced by imported bindings, such as vectors or strings, may also still be mutated through library functions.
* At module scope, declaring a variable with the same name as a top-level binding exposed (under its effective, possibly prefixed name) by a directly imported module produces `ERR_NAME`.
* Function parameters count as variable declarations within the function body's lexical scope. Repeating a parameter name within the same `fun` parameter list, or declaring a function-body-level `var` with the same name as a parameter, produces `ERR_NAME`.

## Functions, Calls, and Returns

User-defined functions have fixed arity and do not support variadic arguments. Calling a non-function value produces `ERR_TYPE`. Calling a fixed-arity function (user-defined or standard library) with fewer or more arguments than its arity, or calling a variadic standard library function with fewer than its minimum argument count, produces `ERR_CALL`.

Functions may return early using `ret expr;`. Execution must not reach the end of a function body without executing a `ret` statement; falling off the end of a function produces `ERR_CALL`. By convention, functions that do not need a meaningful return value return `0`.

The `ret` statement is prohibited outside a `fun` body (`ERR_CALL`). When the entry module finishes executing all top-level statements without calling `exit()`, the program terminates normally with exit code `0`. To terminate early or with a non-zero status code, call `exit()` from the `sys` module.

## Modules and Imports

All `imp` statements must appear at the beginning of a source file before any other statements (`ERR_SYNTAX` otherwise).

If an import string matches a language-provided module name (single-word names with no extension, such as `imp "sys";` or `imp "val";`), it resolves to that language-provided module. Otherwise, it is interpreted as a user module file path by the host environment—with relative paths resolved against the directory of the importing source file—and fails with `ERR_LOAD` if no matching file can be found. Path syntax, separators, drive letters, trailing slashes, and path character encoding are host-defined.

Each imported module is loaded and executed exactly once. Module identity for user modules is determined by the resolved absolute path (or another stable host-defined file identity). Modules execute in depth-first post-order following the order of `imp` statements in each file, starting from the entry module, so every imported module finishes executing before any module that imports it and independent sibling imports execute in `imp` order. Import cycles produce `ERR_LOAD`.

Module-level declarations whose identifiers begin with an underscore (`_`) are private and are not visible to importing modules.

Imports are not transitive. If module A imports B and B imports C, lexical resolution in A can bind to public module-level declarations in B, but not to those in C.
B may "re-export" a symbol from C by declaring a public variable assigned to it.

An import may optionally specify an identifier prefix (any valid `id`, including one beginning with `_`), which is prepended to all public declarations of the imported module solely for name resolution within the importing file. For example, if `a.ity` declares `var x = 5;`, a module with `imp "a.ity";` refers to it as `x`, whereas a module with `imp i_ "a.ity";` refers to it as `i_x`. Both user modules and language-provided modules support identifier prefixing.

A file may import the same module more than once (for example, once with a prefix and once without). When identifier resolution reaches module scope without finding a local declaration, it searches direct imports in the order their `imp` statements appear in the file. If multiple imports expose the same identifier, the first matching import wins.

## Grammar

```ebnf
(* ========================================================================== *)
(* Language Grammar Specification                                             *)
(* Source Encoding: Code Page 437 (CP437)                                     *)
(* Notes:  * Whitespace (0x09, 0x0A, 0x0D, 0x20) and line comments            *)
(*           (from "//" to 0x0A or EOF) are ignored between tokens.           *)
(*         * Keywords take precedence over `id`.                              *)
(*         * Int literals outside [-1,073,741,824 to 1,073,741,823]           *)
(*           are rejected.                                                    *)
(*         * String literals evaluate to CP437 byte arrays. Hex escapes       *)
(*           insert the raw byte value.                                       *)
(*                                                                            *)
(* Notation:                                                                  *)
(*   =         definition                                                     *)
(*   |         alternation                                                    *)
(*   { ... }   repetition (0 or more times)                                   *)
(*   [ ... ]   optional (0 or 1 time)                                         *)
(*   ( ... )   grouping                                                       *)
(*   "..."     literal terminal                                               *)
(*   ? ... ?   prose specification                                            *)
(* ========================================================================== *)

(* --- Lexical Grammar (Tokens) --- *)

imp            = "imp" ;
fun            = "fun" ;
var            = "var" ;
ret            = "ret" ;
if             = "if" ;
else           = "else" ;
while          = "while" ;
lparen         = "(" ;
rparen         = ")" ;
lcurly         = "{" ;
rcurly         = "}" ;
lbrack         = "[" ;
rbrack         = "]" ;
comma          = "," ;
semi           = ";" ;
equal          = "=" ;
plus           = "+" ;
minus          = "-" ;
star           = "*" ;
slash          = "/" ;
percent        = "%" ;
bang           = "!" ;
eqeq           = "==" ;
neq            = "!=" ;
lt             = "<" ;
le             = "<=" ;
gt             = ">" ;
ge             = ">=" ;
andand         = "&&" ;
oror           = "||" ;

id             = letter { letter | digit } ;
int_literal    = digit { digit } ;
string_literal = dquote { unescaped_char | escape_seq } dquote ;

(* Lexical Helpers (not emitted as standalone tokens) *)
dquote         = '"' ;
backslash      = "\" ;
letter         = "A".."Z" | "a".."z" | "_" ;
digit          = "0".."9" ;
hex_digit      = digit | "a".."f" | "A".."F" ;
unescaped_char = ? any CP437 byte (0x00..0xFF) except 0x22 ('"'), 0x5C ('\'), 0x0D (CR), or 0x0A (LF) ? ;
escape_seq     = backslash ( dquote | backslash | "n" | "r" | "t" | "b" | "x" hex_digit hex_digit ) ;

(* --- Syntactic Grammar (Parser) --- *)

file           = { import } stmts ;
import         = imp string_literal semi | imp id string_literal semi;
stmts          = { stmt } ;
stmt           = varstmt | assignstmt | idxassignstmt | retstmt | ifstmt | whilestmt | exprstmt ;
varstmt        = var id equal expr semi ;
assignstmt     = id equal expr semi ;
idxassignstmt  = postfix_expr lbrack expr rbrack equal expr semi ;
retstmt        = ret expr semi ;
ifstmt         = if lparen expr rparen lcurly stmts rcurly [ else lcurly stmts rcurly ] ;
whilestmt      = while lparen expr rparen lcurly stmts rcurly ;
exprstmt       = expr semi ;
expr           = or_expr ;
or_expr        = and_expr { oror and_expr } ;
and_expr       = eq_expr { andand eq_expr } ;
eq_expr        = cmp_expr { ( eqeq | neq ) cmp_expr } ;
cmp_expr       = add_expr { ( lt | le | gt | ge ) add_expr } ;
add_expr       = mul_expr { ( plus | minus ) mul_expr } ;
mul_expr       = unary_expr { ( star | slash | percent ) unary_expr } ;
unary_expr     = ( minus | bang ) unary_expr | postfix_expr ;
postfix_expr   = primary { lparen [ expr { comma expr } ] rparen | lbrack expr rbrack } ;
primary        = id | int_literal | string_literal | funexpr | lparen expr rparen ;
funexpr        = fun lparen [ id { comma id } ] rparen lcurly stmts rcurly ;
```

Additional lexical rules:

* Outside string literals and `//` comments, any byte other than printable ASCII (`0x21..0x7E`) or allowed whitespace (`0x09`, `0x0A`, `0x0D`, `0x20`) produces `ERR_LEX`.
* Integer literals are always parsed in base 10; leading zeros (such as `007`) do not indicate octal. The literal `1073741824` is permitted only as the immediate operand of unary `-` (forming `-1073741824`); any other out-of-range integer literal produces `ERR_LEX`.
* The complete set of string escape sequences is `\"` (`0x22`), `\\` (`0x5C`), `\n` (`0x0A`), `\r` (`0x0D`), `\t` (`0x09`), `\b` (`0x08`), and `\xHH` (the raw byte value `0xHH`). Any other escape sequence produces `ERR_LEX`.

## Standard Library

Itty exposes no global builtin functions without an explicit import. Standard library modules prefer short function names (relying on import prefixing when disambiguation is needed), while avoiding blatant cross-module collisions where practical. Certain standard library functions support variadic arguments even though user-defined functions do not.

By convention, mutating and side-effecting standard library functions that do not produce a meaningful result (such as `print`, `sset`, `spush`, `vset`, `vpush`, and `mset`) return `0`. Passing an argument of the wrong type produces `ERR_TYPE`; passing an invalid number of arguments produces `ERR_CALL`.

### `sys` module

* `argv()`: returns a shared vector of shared strings containing the program's command-line arguments, where element `0` is the entry program's path resolved to an absolute path in a form appropriate for the host filesystem.
* `exit(code)`: takes an integer and terminates the process with that exit code. Behavior for exit codes outside `0..255` is host-defined.
* `print(...)`: accepts one or more values of any type (minimum 1 argument) and prints them in order with no separator between arguments and no trailing newline, returning `0`. Integers are formatted in base 10 (with a leading `-` for negative values), strings are written as raw bytes (assuming a CP437 console), functions and closures print as `<fun>`, vectors print as `<vec>`, and maps print as `<map>`.

### `val` module

The `val` module provides the core primitive operations for all five value types.

* **Identity and type predicates:**
  * `eq(a, b)`: returns `1` if `a` and `b` are equal according to value equality rules (integers by value, strings byte-for-byte, vectors and maps by identity), and `0` otherwise (including when `a` and `b` have different types, or when either or both arguments are function objects).
  * `ne(a, b)`: returns `1` if `eq(a, b)` is `0`, and `0` otherwise.
  * `isint(x)`, `isstr(x)`, `isvec(x)`, `ismap(x)`, `isfun(x)`: return `1` if `x` has the corresponding value type, and `0` otherwise.
* **Boolean logic** (all arguments must be integers; evaluated eagerly; return `1` or `0`):
  * `and(a, b, ...)`: variadic (minimum 2 arguments); returns `1` if all arguments are non-zero, and `0` otherwise.
  * `or(a, b, ...)`: variadic (minimum 2 arguments); returns `1` if any argument is non-zero, and `0` otherwise.
  * `not(a)`: returns `1` if `a` is `0`, and `0` otherwise.
* **Integer arithmetic** (all arguments must be integers; variadic operations fold strictly left-to-right in 31-bit signed arithmetic with overflow checked at each step):
  * `add(a, b, ...)`: variadic (minimum 2 arguments); returns the sum of all arguments.
  * `sub(a, b, ...)`: variadic (minimum 2 arguments); left-associative subtraction (for example, `sub(a, b, c)` computes `(a - b) - c`).
  * `mul(a, b, ...)`: variadic (minimum 2 arguments); returns the product of all arguments.
  * `div(a, b)`: returns `a / b`, truncating toward zero. Division by zero or `div(-1073741824, -1)` produces `ERR_DOMAIN`.
  * `mod(a, b)`: returns the signed remainder matching `div` (same sign as `a`). Modulo by zero produces `ERR_DOMAIN`; `mod(-1073741824, -1)` returns `0`.
  * `neg(a)`: returns `-a`; `neg(-1073741824)` produces `ERR_DOMAIN`.
  * `muldiv(a, b, c)`: computes `(a * b) / c` using a 64-bit signed intermediate with truncation toward zero, producing `ERR_DOMAIN` if `c` is zero or if the final result overflows 31-bit signed range. This supports fixed-point multiplication and division as well as general rational scaling without spurious intermediate overflow.
* **Integer comparisons** (all arguments must be integers; return `1` or `0`):
  * `lt(a, b)`, `le(a, b)`, `gt(a, b)`, `ge(a, b)`: signed integer less-than, less-than-or-equal, greater-than, and greater-than-or-equal.
* **Bitwise operations** (all arguments must be integers; operate on the 31-bit two's-complement bit pattern without overflow; shift counts `n` outside `0..30` produce `ERR_DOMAIN`):
  * `band(a, b, ...)`, `bor(a, b, ...)`, `bxor(a, b, ...)`: variadic (minimum 2 arguments); bitwise AND, OR, and XOR.
  * `bnot(a)`: bitwise NOT.
  * `shl(a, n)`: left shift by `n` bits (zero-filling low bits).
  * `shr_s(a, n)`: arithmetic right shift by `n` bits (sign-extending the high bit).
  * `shr_u(a, n)`: logical right shift by `n` bits (zero-filling high bits).
* **Strings:**
  * `str(len, byte)`: returns a new string of length `len` (`len < 0` produces `ERR_DOMAIN`), with every byte initialized to `byte & 0xFF`.
  * `slen(s)`: returns the length of `s` in bytes.
  * `sget(s, i)`: returns the byte at index `i` as an integer in `0..255`.
  * `sset(s, i, byte)`: sets the byte at index `i` to `byte & 0xFF`, returning `0`.
  * `spush(s, byte)`: appends `byte & 0xFF` to the end of `s`, returning `0`.
  * `spop(s)`: removes and returns the last byte (`0..255`) of `s`; produces `ERR_DOMAIN` if `s` is empty.
  * `scat(...)`: concatenates one or more string arguments (minimum 1 argument) and always returns a newly allocated string (even when given a single argument).
  * `fmt(...)`: formats one or more arguments (minimum 1 argument) using the same rules as `sys`'s `print(...)` and always returns a newly allocated string (even when given a single string argument).
* **Vectors:**
  * `vec(...)`: returns a new vector initialized with zero or more given elements.
  * `vlen(v)`: returns the number of elements in `v`.
  * `vget(v, i)`: returns the element at index `i`.
  * `vset(v, i, val)`: sets the element at index `i` to `val`, returning `0`.
  * `vpush(v, val)`: appends `val` to the end of `v`, returning `0`.
  * `vpop(v)`: removes and returns the last element of `v`; produces `ERR_DOMAIN` if `v` is empty.
* **Maps** (keys must be integers or strings; any other key type produces `ERR_TYPE`):
  * `map(...)`: returns a new map initialized from zero or an even number of alternating `key, val` arguments (e.g., `map("x", 10, "y", 20)`). Passing an odd number of arguments produces `ERR_CALL`. Duplicate keys are processed left-to-right, with later values overwriting earlier ones.
  * `mlen(m)`: returns the number of entries in `m`.
  * `mhas(m, k)`: returns `1` if `m` contains key `k`, and `0` otherwise.
  * `mget(m, k)` / `mget(m, k, default)`: returns the value associated with `k` in `m`. If `k` is not present, returns `default` when given 3 arguments, or produces `ERR_DOMAIN` when given 2 arguments. Passing fewer than 2 or more than 3 arguments produces `ERR_CALL`.
  * `mset(m, k, val)`: associates `k` with `val` in `m` (inserting or overwriting), returning `0`.
  * `mdel(m, k)`: removes `k` from `m` if present; returns `1` if an entry was removed, and `0` if `k` was not present.
  * `mkeys(m)`: returns a new vector containing all keys currently in `m` (in unspecified order), with string keys returned as newly allocated mutable copies.

## Open Questions

The following details need to be resolved before this specification is complete.

1. **File and stream I/O:** Design the standard library module for file and stream I/O.
