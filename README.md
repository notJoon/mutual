# mutual

The scalar execution path supports integers up to 64 bits, booleans, local bindings and stores, direct function calls, `if`, and scalar `match` with guards. Use Zig 0.17.1 to build the compiler and Clang to link its LLVM IR.

```sh
zig build
zig-out/bin/mutualc run examples/scalar.mt
zig-out/bin/mutualc emit-llvm examples/scalar.mt --standalone > scalar.ll
clang -O2 scalar.ll -o scalar
./scalar
```

Both executions print `42`. The standalone entry calls the language's zero-argument `main` and prints its complete signed integer, unsigned integer, boolean, or unit result. Plain `emit-llvm` preserves the language function signatures for embedding. `emit-nir` prints the intermediate representation.

`zig build test-native` compares interpreter and optimized native output against the same expected values. `zig build test` also runs the compiler and language-design regression tests. The CLI checks native target support with `check` and `emit-llvm`. Unsupported execution features produce a source diagnostic. Ordinary integer arithmetic traps on overflow with a debug compiler and wraps with a release compiler. Explicit wrapping and saturating operators use the same semantics in both builds.

Returned views retain field paths across direct calls. For example, `from h.title` (or `from *h.title`) bounds the result to that field without narrowing the input borrow. Interface locks use zero-based field indices such as `*p0.1.0` and reject wider return origins. A helper that initializes a late static on every path before reading it no longer requires the caller to initialize it.
