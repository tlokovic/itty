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
    while (lt(i, vlen(items))) {
      var val = vget(items, i);
      if (gt(val, 0)) {
        total = add(total, mul(val, step));
      } else {
        print("Skipping non-positive value\n");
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

var label = "Result:\x20";
print(scat(label, fmt(res), "\n")); // Prints "Result: 50"
```

## Value Types

Itty has four value types, all of which reside on the garbage-collected heap:

* **32-bit signed integers**, represented in two's complement (range `-2,147,483,648` to `2,147,483,647`). Signed arithmetic overflow and division or modulo by zero produce an error. Signed division and modulo (including `muldiv`) truncate toward zero, so the remainder has the same sign as the dividend. Bitwise operations operate directly on the 32-bit two's-complement bit pattern and do not overflow; shift counts must be in `0..31` (any value outside `0..31` produces an error).
* **Mutable heterogeneous vectors** containing arbitrary values, indexed from `0`. Accessing a negative index or an index greater than or equal to the vector's length produces an error.
* **Mutable strings**, which are raw byte arrays supporting all byte values (`0x00..0xFF`), including `0x00` as ordinary data, and interpreted as CP437 when used as text. Strings are indexed from `0`; accessing a negative index or an index greater than or equal to the string's length produces an error. An implementation may internally append a hidden trailing `0x00` byte to simplify interoperability with its host environment, but any such terminator is not part of the language specification or visible to Itty programs.
* **Function objects**, including closures and partially applied functions.

Value equality (`eq`) compares integers by value, strings byte-for-byte by value, and vectors by reference identity. Comparing values of different types, or comparing any function object (including two function objects), always returns `0`.

Evaluating a string literal behaves as if it allocates a fresh mutable string on each evaluation, so mutating the resulting string does not affect subsequent evaluations of the same literal. Implementations are free to use optimizations such as copy-on-write or static analysis provided they preserve this observable behavior.

## Execution and Error Model

Expression evaluation proceeds strictly from left to right. In a function call `callee(arg1, arg2, ...)`, the callee expression is evaluated first, followed by each argument expression in order.

All language-level errors are immediate and fatal, terminating the process with a non-zero exit status (implementations may print an unspecified diagnostic message to the console). Lexical and syntax errors (grammar violations, invalid escape sequences, out-of-range integer literals, and illegal source bytes) must be rejected before execution begins. For all other errors, an implementation must report the error no later than the point at which the erroneous condition is reached during execution, and is permitted to detect and report it earlier (for example, statically). A program containing a semantic error in unexecuted code is invalid, and implementations may either reject it statically or only if the code is reached. No guarantees are made about program behavior or side effects if the program eventually encounters an error.

## Control Flow

`if`, `while`, and standard library functions that perform boolean logic (such as `and` and `or`) accept only integers as logical inputs. Any non-zero integer is treated as true, and zero is treated as false. All predicate and logical functions return strictly `0` for false and `1` for true. Because logical operations are ordinary functions rather than syntax, all arguments are evaluated eagerly with no short-circuiting.

Supplying a non-integer value to `if`, `while`, or a function expecting a logical value produces an error.

## Lexical Scoping and Environments

Functions (`fun` bodies), `if` and `else` blocks, and `while` loop bodies each introduce a nested lexical scope. Conceptually, each active lexical scope is represented by an internal heap-allocated environment frame that links to its enclosing scope frame.

A scope frame grows dynamically as `var` statements execute within that scope. When `var id = expr;` executes, `expr` is evaluated first (before `id` is added to the current scope frame), and `id` is then bound in the current scope frame. Identifier lookup searches from the innermost active scope frame outward to the module scope, binding to the first matching declaration that has already been executed at the time of lookup.

When a `fun` expression is evaluated, it produces a closure that links to the innermost enclosing scope frame active at the point of evaluation, not at the call site. Because scope frames grow as declarations execute, a closure may reference variables in an enclosing scope that are declared after the `fun` expression is evaluated, provided those declarations have executed before the closure is called:

```code
var f = fun() { print(j); ret 0; };
f(); // Error: j has not been declared yet.
var j = 7;
f(); // Valid: j is now declared in the enclosing scope.
```

Recursive functions follow the same rule: when `var f = fun(...) { ... f(...); ... };` executes, the `fun` expression evaluates first and `f` is then added to the enclosing scope frame, making `f` visible whenever the closure is subsequently called.

Each iteration of a `while` loop creates a fresh scope frame for the loop body. Consequently, closures created during different iterations of a loop capture distinct body frames and distinct instances of any variables declared inside the loop body.

## Variable Bindings

* Redeclaring a variable with the same name as an earlier binding in the same lexical scope is an error.
* Nested scopes (including `fun` scopes—covering both parameters and body—`if`/`else` blocks, and `while` bodies) may shadow bindings from outer lexical scopes, module scope, and imported modules.
* Assignments (`id = expr;`) must resolve to an existing declaration in the current or an enclosing lexical scope; assigning to an undeclared identifier is an error.
* Imported bindings are read-only. Assigning to an identifier that resolves to an imported module's declaration is an error. (Mutable values referenced by imported bindings, such as vectors or strings, may still be mutated through library functions.)
* At module scope, declaring a variable with the same name as a top-level binding exposed (under its effective, possibly prefixed name) by a directly imported module is an error.
* Function parameters count as variable declarations within the function body's lexical scope. Repeating a parameter name within the same `fun` parameter list, or declaring a function-body-level `var` with the same name as a parameter, is an error.

## Functions, Calls, and Returns

User-defined functions have fixed arity and do not support variadic arguments. Calling a non-function value, calling a fixed-arity function (user-defined or standard library) with fewer or more arguments than its remaining unbound parameters, or calling a variadic standard library function with fewer than its remaining minimum argument count is an error.

Partial application is performed explicitly using the variadic `bind` function from the `val` standard library module, which works on both user-defined and standard library functions (including variadic ones). Bound arguments are prepended left-to-right. For fixed-arity functions, passing more arguments to `bind` than the target function has remaining unbound parameters is an error. For variadic functions, the remaining minimum argument count becomes `max(0, min_arity - bound_count)`. Eagerly type-checking bound arguments against a standard library function's parameter types at `bind` time is permitted, but not required (type checks may be deferred until the resulting function is called).

Functions may return early using `ret expr;`. Execution must not reach the end of a function body without executing a `ret` statement; falling off the end of a function is an error. By convention, functions that do not need a meaningful return value return `0`.

The `ret` statement is prohibited outside a `fun` body. When the entry module finishes executing all top-level statements without calling `exit()`, the program terminates normally with exit code `0`. To terminate early or with a non-zero status code, call `exit()` from the `sys` module.

## Modules and Imports

All `imp` statements must appear at the beginning of a source file before any other statements.

Import paths always use `/` as the path separator. If an import string matches a language-provided module name (such as `imp "sys";`), it resolves to that language-provided module. Otherwise, it is resolved as a user module file path (such as `imp "foo.ity";` or `imp "../foo.ity";`)—relative to the directory of the importing source file if it does not start with `/`, or as an absolute path if it does—and fails with an error if no matching file can be found. Non-`/` characters (such as `\` or `0x00`) are not treated as path separators by Itty and are simply passed to the host filesystem as part of the path.

Each imported module is loaded and executed exactly once. Module identity for user modules is determined by lexically normalizing the resolved import path (resolving `.` and `..` segments, clamping `..` at the root, and collapsing repeated `/` separators) rather than by OS-level symlink resolution. Modules execute in depth-first post-order following the order of `imp` statements in each file, starting from the entry module, so every imported module finishes executing before any module that imports it and independent sibling imports execute in `imp` order. Import cycles are an error.

Module-level declarations whose identifiers begin with an underscore (`_`) are private and are not visible to importing modules.

Imports are not transitive. If module A imports B and B imports C, lexical resolution in A can bind to public module-level declarations in B, but not to those in C.
B may "re-export" a symbol from C by declaring a public variable assigned to it.

An import may optionally specify an identifier prefix, which is prepended to all public declarations of the imported module solely for name resolution within the importing file. For example, if `a.ity` declares `var x = 5;`, a module with `imp "a.ity";` refers to it as `x`, whereas a module with `imp i_ "a.ity";` refers to it as `i_x`. Both user modules and language-provided modules support identifier prefixing.

A file may import the same module more than once (for example, once with a prefix and once without). When identifier resolution reaches module scope without finding a local declaration, it searches direct imports in the order their `imp` statements appear in the file. If multiple imports expose the same identifier, the first matching import wins.

## Grammar

```ebnf
(* ========================================================================== *)
(* Language Grammar Specification                                             *)
(* Source Encoding: Code Page 437 (CP437)                                     *)
(* Notes:  * Whitespace (0x09, 0x0A, 0x0D, 0x20) and line comments            *)
(*           (from "//" to 0x0A or EOF) are ignored between tokens.           *)
(*         * Keywords take precedence over `id`.                              *)
(*         * Int literals outside [-2,147,483,648 to 2,147,483,647]           *)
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
comma          = "," ;
semi           = ";" ;
equal          = "=" ;

id             = letter { letter | digit } ;
int_literal    = [ "-" ] digit { digit } ;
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
stmt           = varstmt | assignstmt | retstmt | ifstmt | whilestmt | exprstmt ;
varstmt        = var id equal expr semi ;
assignstmt     = id equal expr semi ;
retstmt        = ret expr semi ;
ifstmt         = if lparen expr rparen lcurly stmts rcurly [ else lcurly stmts rcurly ] ;
whilestmt      = while lparen expr rparen lcurly stmts rcurly ;
exprstmt       = expr semi ;
expr           = id | int_literal | string_literal | funcall | funexpr ;
funcall        = expr lparen [ expr { comma expr } ] rparen ;
funexpr        = fun lparen [ id { comma id } ] rparen lcurly stmts rcurly ;
```

Additional lexical rules:

* Outside string literals and `//` comments, any byte other than printable ASCII (`0x21..0x7E`) or allowed whitespace (`0x09`, `0x0A`, `0x0D`, `0x20`) is a lexical error.
* Integer literals are always parsed in base 10; leading zeros (such as `007` or `-0`) do not indicate octal. Whitespace is not permitted between `-` and the following digits.
* The complete set of string escape sequences is `\"` (`0x22`), `\\` (`0x5C`), `\n` (`0x0A`), `\r` (`0x0D`), `\t` (`0x09`), `\b` (`0x08`), and `\xHH` (the raw byte value `0xHH`). Any other escape sequence is a lexical error.

## Standard Library

Itty exposes no global builtin functions without an explicit import. Standard library modules prefer short function names (relying on import prefixing when disambiguation is needed), while avoiding blatant cross-module collisions where practical. Certain standard library functions support variadic arguments even though user-defined functions do not.

By convention, mutating and side-effecting standard library functions that do not produce a meaningful result (such as `print`, `sset`, `spush`, `vset`, and `vpush`) return `0`. Passing an argument of the wrong type or an invalid number of arguments to any standard library function produces an error.

### `sys` module

* `argv()`: returns a shared vector of shared strings containing the program's command-line arguments, where element `0` is the entry program's path resolved to an absolute path in a form appropriate for the host filesystem.
* `exit(code)`: takes an integer and terminates the process with that exit code. Behavior for exit codes outside `0..255` is host-defined.
* `print(...)`: accepts one or more values of any type (minimum 1 argument) and prints them in order with no separator between arguments and no trailing newline, returning `0`. Integers are formatted in base 10 (with a leading `-` for negative values), strings are written as raw bytes (assuming a CP437 console), functions and closures print as `<fun>`, and vectors print as `<vec>`.

### `val` module

The `val` module provides the core primitive operations for all four value types.

* **Identity and type predicates:**
  * `eq(a, b)`: returns `1` if `a` and `b` are equal according to value equality rules (integers by value, strings byte-for-byte, vectors by identity), and `0` otherwise (including when `a` and `b` have different types, or when either or both arguments are function objects).
  * `ne(a, b)`: returns `1` if `eq(a, b)` is `0`, and `0` otherwise.
  * `isint(x)`, `isstr(x)`, `isvec(x)`, `isfun(x)`: return `1` if `x` has the corresponding value type, and `0` otherwise.
* **Boolean logic** (all arguments must be integers; evaluated eagerly; return `1` or `0`):
  * `and(a, b, ...)`: variadic (minimum 2 arguments); returns `1` if all arguments are non-zero, and `0` otherwise.
  * `or(a, b, ...)`: variadic (minimum 2 arguments); returns `1` if any argument is non-zero, and `0` otherwise.
  * `not(a)`: returns `1` if `a` is `0`, and `0` otherwise.
* **Integer arithmetic** (all arguments must be integers; variadic operations fold strictly left-to-right in 32-bit signed arithmetic with overflow checked at each step):
  * `add(a, b, ...)`: variadic (minimum 2 arguments); returns the sum of all arguments.
  * `sub(a, b, ...)`: variadic (minimum 2 arguments); left-associative subtraction (for example, `sub(a, b, c)` computes `(a - b) - c`).
  * `mul(a, b, ...)`: variadic (minimum 2 arguments); returns the product of all arguments.
  * `div(a, b)`: returns `a / b`, truncating toward zero. Division by zero or `div(-2147483648, -1)` produces an error.
  * `mod(a, b)`: returns the signed remainder matching `div` (same sign as `a`). Modulo by zero produces an error; `mod(-2147483648, -1)` returns `0`.
  * `neg(a)`: returns `-a`; `neg(-2147483648)` produces an error.
  * `muldiv(a, b, c)`: computes `(a * b) / c` using a 64-bit signed intermediate with truncation toward zero, producing an error if `c` is zero or if the final result overflows 32-bit signed range. This supports fixed-point multiplication and division as well as general rational scaling without spurious intermediate overflow.
* **Integer comparisons** (all arguments must be integers; return `1` or `0`):
  * `lt(a, b)`, `le(a, b)`, `gt(a, b)`, `ge(a, b)`: signed integer less-than, less-than-or-equal, greater-than, and greater-than-or-equal.
* **Bitwise operations** (all arguments must be integers; operate on the 32-bit two's-complement bit pattern without overflow; shift counts `n` outside `0..31` produce an error):
  * `band(a, b, ...)`, `bor(a, b, ...)`, `bxor(a, b, ...)`: variadic (minimum 2 arguments); bitwise AND, OR, and XOR.
  * `bnot(a)`: bitwise NOT.
  * `shl(a, n)`: left shift by `n` bits (zero-filling low bits).
  * `shr_s(a, n)`: arithmetic right shift by `n` bits (sign-extending the high bit).
  * `shr_u(a, n)`: logical right shift by `n` bits (zero-filling high bits).
* **Strings:**
  * `str(len, byte)`: returns a new string of length `len` (`len < 0` produces an error), with every byte initialized to `byte & 0xFF`.
  * `slen(s)`: returns the length of `s` in bytes.
  * `sget(s, i)`: returns the byte at index `i` as an integer in `0..255`.
  * `sset(s, i, byte)`: sets the byte at index `i` to `byte & 0xFF`, returning `0`.
  * `spush(s, byte)`: appends `byte & 0xFF` to the end of `s`, returning `0`.
  * `spop(s)`: removes and returns the last byte (`0..255`) of `s`; produces an error if `s` is empty.
  * `scat(...)`: concatenates one or more string arguments (minimum 1 argument) and always returns a newly allocated string (even when given a single argument).
  * `fmt(...)`: formats one or more arguments (minimum 1 argument) using the same rules as `sys`'s `print(...)` and always returns a newly allocated string (even when given a single string argument).
* **Vectors:**
  * `vec(...)`: returns a new vector initialized with zero or more given elements.
  * `vlen(v)`: returns the number of elements in `v`.
  * `vget(v, i)`: returns the element at index `i`.
  * `vset(v, i, val)`: sets the element at index `i` to `val`, returning `0`.
  * `vpush(v, val)`: appends `val` to the end of `v`, returning `0`.
  * `vpop(v)`: removes and returns the last element of `v`; produces an error if `v` is empty.
* **Functions:**
  * `bind(f, ...)`: takes a function object followed by one or more arguments (minimum 2 arguments total) to bind left-to-right, returning a new function object. For fixed-arity functions, passing more arguments than `f` has remaining unbound parameters is an error; for variadic functions, bound arguments are prepended and the remaining minimum argument count becomes `max(0, min_arity - bound_count)`. Eager type-checking of bound arguments for standard library functions is permitted, but not required.

## Open Questions

The following details need to be resolved before this specification is complete.

1. **File and stream I/O:** Design the standard library module for file and stream I/O.
