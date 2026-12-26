# Brief: write a realistic program in mutual

You are writing one non-trivial program in **mutual**, a new systems language, to test how
the compiler and interpreter behave on real code (parsers, algorithms, data structures).
Finding compiler bugs is as valuable as finishing the program.

## Read first

- `docs/grammar.md`: grammar and checking rules (Korean). Read it fully.
- `docs/mutual 언어 설계 v0.1 (export).md`: design doc, if the grammar is unclear.
- Working programs: `experiments/composition/pairs/*.mt`, `experiments/composition/triples/*.mt`,
  `tests/soundness/must_output/*.mt`, `tests/soundness/must_accept/**/*.mt`.

Do not read or modify `packages/` or `src/`. Do not run `zig build` or git commands.

## What runs today (`zig-out/bin/mutualc run file.mt` prints main's return value)

- Structs, enums (with payloads, generic enums), `match`, traits with instances, generics,
  tuples, `Box` (`box(v)`, `*b`), `linear` types, views `&T`/`&mut T`/`&out T`, `from`,
  `static`, `while`, `loop`, `break`, `continue`, `become`, recursion.
- Fixed-size arrays `[T; N]`, literals `[a, b, c]`, indexing `a[i]` (read and `a[i] := v`),
  `xs.len()`; `&[T; N]` passes where `&[T]` is expected. Out-of-bounds traps at run time.
- `char` literals and comparisons (`c >= '0'`).

## Not available (do not spend attempts on these; note them if they block you)

- String literals, casts (`as`; there are none: map `char` to digits with `match`),
  closures, `for`, `?`, nested `fn`, `unbox`, calling a trait method on a type parameter,
  uninitialised declarations `mut x: T` (always give an initial value), `Vec`.
- `out` is a reserved word; do not use it as a name.
- `match` on a view needs an explicit deref: `match *r { ... }`.
- Interpreter fuel: about a million basic blocks per run; keep inputs modest.

## Task

Write `examples/programs/<name>.mt` (your assignment is below). Requirements:

1. It must be a real program of 150–400 lines, not a toy: several functions, its own data
   types, non-trivial control flow, and views/`&mut`/`&out` where they naturally fit.
2. `main()` takes no arguments and returns `u32` or `u64`. It runs the program on several
   embedded inputs and returns a checksum that combines the results, so that a wrong
   answer anywhere changes the value. The first lines are comments:
   `-- program: <name>`, `-- expect: <N>`, and a short description.
3. Compute the expected value independently (by hand, or by writing the same algorithm in
   Python under `/private/tmp/claude-501/s/047856940559/scratchpad/programs/<name>/` and
   running it). State how you computed it in a comment.

Check every attempt with:

```
experiments/composition/try.sh <name> examples/programs/<name>.mt
```

(It logs the attempt under `experiments/composition/log/<name>/` and prints `check:`,
`run:` and PASS/FAIL against `-- expect`.) Write the program incrementally: get small
pieces passing first, then grow it.

## Bugs

When the compiler rejects something you believe is valid per `docs/grammar.md`, accepts
something invalid, crashes, or the run returns a wrong value or a Dynamic* error on a
program the checker accepted, reduce it to a minimal program (under 20 lines) and save it
as `examples/programs/bugs/<name>_<n>.mt` with a comment explaining expected vs actual
behaviour. Then work around it and keep going.

## Report (your final message)

- PASS or not, the number of attempts, final line count.
- Each bug file with a one-line summary, classified as: wrong rejection, wrong acceptance,
  crash, wrong value, interpreter false alarm, missing feature, bad diagnostic.
- At most 5 observations about what made the program hard to write in mutual.
