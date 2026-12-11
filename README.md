# itty
A tiny dynamically typed, garbage collected language

## Example

This small example shows every syntactic feature of the language.

```code
imp "../foo.ity";

// Returns a closure that accumulates a running total
var make_summer = fun(step) {
  var total = 0;
  ret fun(items) {
    var i = 0;
    while (lt(i, len(items))) {
      var val = elt(items, i);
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
push(nums, 2);
push(nums, -5);
push(nums, 3);

var sum_by_ten = make_summer(10);
var res = sum_by_ten(nums);

var label = "Result:\x20";
str_append(label, i2s(res));
print(cat(label, "\n")); // Prints "Result: 50"

```

## Value Types

Itty has only four value types, all of which live on the garbage collected heap:

* 32-bit signed integers
* Mutable heterogeneous vectors of values
* Mutable byte arrays (for raw data buffers and CP437-encoded strings)
* Function objects (including closures that partially or fully bind parameters)

## Control flow

`if`, `while`, and functions performing boolean logic (e.g. `and`, `or`) only accept
integers. Any non-zero integer is considered true.

Non-integer values in `if`, `while`, and functions expecting logical values produce
a runtime error.

## Imports

Imports resolve relative paths relative to the path of the source file.

Each imported module is loaded exactly once, and is guaranteed to execute fully before
any importing module (topological sort order). Import cycles are rejected.

## Variable bindings

It is an error to declare a variable with the same name as an earlier binding in the
same lexical scope.

Assignments must appear after the declaration, and in a scope that lexically resolves
the identifier to that declaration.

Imported bindings are read-only, so it's an error to assign to an identifier that resolves
to an imported module's declaration. (The data in the imported module is not read-only,
but the bindings are.)

At module level, it is an error to declare a variable with the same name as a top-level
binding in a directly imported module. (This means changes to an imported module may
cause your module to break, but ensures no unintended shadowing.)

Function parametrs count as variable declarations within the function body's lexical scope.
It is an error to use the same paramater name twice in a `fun` parameter list.

## Lexical resolution

Functions, `if` statements, and `while` statements introduce nested lexical scopes
containing the variable declarations within.

Identifiers are resolved from innermost lexical scope to outermost, binding to the
first match. From module scope, lookup attempts each import in order.

Imports are not transitive: if A imports B and B imports C, lexical resolution in A can
bind to module-level variables in B, but *not* in C.

Function lexical scope falls through to the scope enclosing the function declaration
(`fun` expression), not the call site.

## Function returns

Functions may return early. It is an error for a function to end without a return statement.
(If a return value is not needed, return zero by convention.)

`ret` is prohibited at module scope.  Use `exit()` to exit the program with a
non-zero return code.

## Grammar

``` ebnf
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
import         = imp string_literal semi ;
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


