# itty

Itty is a small, dynamically typed, garbage-collected programming language with lexical scoping, closures, maps, vectors, mutable strings, and a simple module system. It is designed to be practical on resource-constrained bare-metal systems (specifically [Oasis32](https://github.com/toddlewis/Oasis32)) while remaining clean enough for independent implementations.

## Specification (`helpfiles/`)

The authoritative language specification lives in plain-text, 80-column helpfiles formatted for direct use on Oasis32 (`help <topic>`):

- [`helpfiles/itty.txt`](helpfiles/itty.txt) — Overview, example, value types, and error codes
- [`helpfiles/itty-introduction.txt`](helpfiles/itty-introduction.txt) — Tutorial and orientation for experienced programmers
- [`helpfiles/itty-lang.txt`](helpfiles/itty-lang.txt) — Control flow, operators, indexing, scoping, functions, and modules
- [`helpfiles/itty-grammar.txt`](helpfiles/itty-grammar.txt) — Formal lexical and syntactic grammar (EBNF)
- [`helpfiles/itty-stdlib.txt`](helpfiles/itty-stdlib.txt) — Standard library reference (`std` and `opfuncs`)

Oasis32-specific documentation lives in [`oasis32/helpfiles/`](oasis32/helpfiles/):

- [`oasis32/helpfiles/ittyc.txt`](oasis32/helpfiles/ittyc.txt) — `ittyc` compiler CLI, diagnostics, and Oasis32 limits

## Repository Layout

- `helpfiles/` — Portable Itty language specification (7-bit ASCII, <= 80 cols)
- `ittytests/` — Shared data-driven `.ittytest` conformance test suites (`lang.ittytest`, `types.ittytest`, `modules.ittytest`)
- `python/` — Reference Python interpreter (`itty.py`) and test driver (`itty_test.py`)
- `oasis32/` — Bare-metal RV32IMAC compiler (`ittyc`), VM stub, test runner (`ittytest`), design notes (`oasis32/README.md`), and Oasis32 helpfiles (`oasis32/helpfiles/`)

## Running Tests

Run the conformance suite against the Python reference implementation:

```sh
python python/itty_test.py
```

Build the Oasis32 DOS executables (`ittyc`, `ittytest`, `itty_vm_stub`):

```sh
cmake --build oasis32/build
```
