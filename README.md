# mutual

`mutual` is a strict, expression-oriented functional systems programming language with ownership and lifetime-free 2nd-class views (`&T`, `&mut T`, `&out T`), place-based origin and backward liveness borrow checking, and monomorphized code generation without GC or stack unwinding.

## Design Specification (v0.1.0)

- **[Language Design v0.1.0](docs/mutual%20언어%20설계%20v0.1%20(export).md):** Core ownership model, 2nd-class views, usage grades (`copy`, affine, `linear`), rank-1 generics (`<T>`, `::<T>`), 3-component function summaries (`ret`, `flow`, `init`), unified public `from` boundary contracts, and systems programming features.
- **[Grammar & Semantic Rules](docs/grammar.md):** Complete v0.1.0 EBNF grammar (`fn` declarations, `=` with local shadowing vs `:=` store, strict ASI, bitwise operator parenthesization, constructor-only named arguments) and post-parse checking rules.
- **[Morphism-Oriented Programming](docs/morphism-oriented-programming.md):** Context transitions, helper extraction invariants, field-path origin precision, and composition regression suite.
- **[Concurrency & Session Types (v0.2.0 Roadmap)](docs/concurrent.md):** Structured concurrency, cancellation cleanup, and linear session types deferred from v0.1.0 core to v0.2.0.

### v0.1.0 Core Highlights

- **Lifetime-free borrow checking:** RPO CFG NIR, place-based origin propagation, backward liveness, per-component tuple return origins, `from *p` reborrow soundness, and `from disjoint *p` for `unsafe` split primitives (`split_at_mut`, `IterMut::next`).
- **Unified module boundary (no `.mti` lockfiles):** Private functions infer precise 3-component summaries (`ret`, `flow`, `init`) with field-path precision; public boundaries (`pub fn`, `trait` methods, `dyn`, `fn` pointers, `extern fn`) expose only their declared `from` contract (all view slots by default). In `impl T`, a `pub fn` can name fields owned by `T` in `from`, including private ones. Other steps and public functions outside an impl require public fields on public types.
- **Clean ergonomics:** `fn` keyword for declarations, `impl T` for inherent methods, `impl Trait for T` for trait implementations, `<T>` / `::<T>` for generics, `=` for bindings (local shadowing allowed) vs `:=` for stores, explicit `&mut` on ordinary calls, automatic exclusive borrow on `mut` / `&mut` method receivers (`v.push(7)`) and mutable closure calls (`f(x)`).
- **Predictable systems core:** Standard-width integers (`u8`–`u64`, `usize`, `i8`–`i64`, `isize`), explicit allocators (`Box<T, A>`, `Vec<T, A>`), `Mmio<T>`, `pinned` / `extern struct`, panic = abort, and immutable `static` (`Share`) with `IrqLock<T>` / `Mutex<T>` / `Atomic<T>` for shared mutable state.

## Building & Running

The scalar execution path supports standard-width integers up to 64 bits, booleans, local bindings and stores, direct function calls, `if`, and scalar `match` with guards. Use Zig 0.17.1 to build the compiler and Clang to link its LLVM IR.

```sh
zig build
zig-out/bin/mutualc run examples/scalar.mt
zig-out/bin/mutualc emit-summary examples/scalar.mt
zig-out/bin/mutualc emit-llvm examples/scalar.mt --standalone > scalar.ll
clang -O2 scalar.ll -o scalar
./scalar
```

Both executions print `42`. The standalone entry calls the language's zero-argument `main` and prints its complete signed integer, unsigned integer, boolean, or unit result. Plain `emit-llvm` preserves the language function signatures for embedding. `emit-nir` prints the intermediate representation.

`emit-summary <file.mt>` shows inferred return origins (`ret`), stores of views (`flow`), and definitely initialized output parameters (`init`) alongside each caller contract. Declarations without bodies show only the contract. `*p` denotes the pointee, `content(p)` the views stored there, and `~` a widened path. A component number identifies a part of a returned aggregate. When a default contract causes a borrow error, the compiler can suggest a `from` clause after checking the edit.

`zig build test-native` compares interpreter and optimized native output against the same expected values. `zig build test` also runs the compiler and language-design regression tests. The CLI checks native target support with `check` and `emit-llvm`. Unsupported execution features produce a source diagnostic. Ordinary integer arithmetic (`+`, `-`, `*`) traps on overflow in debug builds, wraps in release builds, and produces a compile error during constant evaluation. Explicit wrapping (`+%`, `-%`, `*%`) and saturating (`+|`, `-|`) operators use the same semantics in all builds.

Returned views retain field paths across private calls. Across public boundaries (`pub fn`, `trait` methods, `dyn`, `fn` pointers, `extern fn`), callers rely solely on declared `from` contracts (for example, `from h.title` or `from disjoint *s`) with source signatures as the single source of truth.
