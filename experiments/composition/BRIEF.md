# Writer brief: feature-pair programs in mutual

You are writing small programs in **mutual**, a new systems language, to measure how its
features compose. Every compile attempt you make is logged and counted, so the log is the
data — do not try to hide failed attempts, and do not "pre-check" with anything else.

## Read first (and only these)

- `docs/grammar.md` — full grammar and checking rules (Korean).
- `experiments/composition/features/*.mt` — one working program per feature. These show
  the syntax that the current compiler actually accepts.
- You may consult `docs/mutual 언어 설계 v0.1 (export).md` if the grammar is unclear.

Do **not** read `packages/`, `src/`, `tests/` or other files under `experiments/` — we are
measuring how hard the language is to write from its documentation.

## Feature codes

See `experiments/composition/features.txt`. A pair like `GL` means "generic + linear".

## Task

For each pair id in your list, write `experiments/composition/pairs/<ID>.mt` such that:

1. The two features **genuinely interact** (e.g. `PW`: a field borrow that lives across
   loop iterations; `GL`: a generic function that receives and consumes a linear value).
   Using them side by side without interaction does not count.
2. 10–30 lines. Put **one statement per line** inside blocks (no `;`-joined lines except
   inside a one-line match arm list), so statements can be moved around later.
3. First two lines are comments:
   `-- pair: <ID>` and `-- expect: <N>` where N is the value `main` returns.
4. `main()` takes no arguments and returns `u32`, `u64` or `bool`.
5. Avoid constructs the execution oracle cannot run: closures/lambdas, indexing `a[i]`,
   arrays, `for`, `?`, strings, nested `fn` declarations, calling trait methods on a type
   parameter. `while`, `loop`, `break`, `continue`, `become` are fine.

Check every attempt with:

```
experiments/composition/try.sh <ID> experiments/composition/pairs/<ID>.mt
```

It prints the static verdict (`check:`), the dynamic result (`run:`) and `PASS`/`FAIL`.
A pair is done on `PASS`. Fix and retry on `FAIL`.

If a pair still fails after **8 attempts**, or you conclude the combination cannot be
expressed with what the compiler supports, stop that pair and record it as blocked.

## Report

Append one line per pair to `experiments/composition/pairs/_report_<batch>.tsv`:

```
<ID>\t<PASS|BLOCKED>\t<attempts>\t<one-line note: what the interaction is, or why blocked;
mention any rejection you believe is wrong (the program is safe but the checker rejected it)>
```

Your final message: the table above plus at most 5 bullet observations about which
feature interactions were hardest to write and why (cite the diagnostic codes you hit).
Do not modify any file outside `experiments/composition/pairs/` and `experiments/composition/log/`.
Do not run `zig build` or git commands.
