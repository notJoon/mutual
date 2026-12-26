# Writer brief: feature triples and their unsafe twins

Same setup as `experiments/composition/BRIEF.md` (read it first; its rules on what to read,
the feature codes, the oracle-friendly subset and `try.sh` all apply). Differences:

1. Ids are triples (e.g. `PWB`). Write `experiments/composition/triples/<ID>.mt`: all three
   features must interact in one data flow (not three side-by-side snippets). 15–40 lines.
   Check with `try.sh <ID> experiments/composition/triples/<ID>.mt` until PASS (max 8 attempts).
2. Then write the **unsafe twin** `experiments/composition/triples/<ID>_bad.mt`: the smallest
   edit of the PASS program that a sound checker must reject because it would break memory
   safety, initialization or linearity at run time (use after move, write while a view is
   live, view outliving its place, linear value dropped or used twice, reading a place an
   `&out` call has not filled, ...). Aim at the *interaction* of the three features — the
   kind of mistake a programmer could plausibly make there. First line `-- pair: <ID>_bad`,
   second line `-- expect: reject`, third line `-- why: <one sentence>`.
   Run it once with `try.sh <ID>_bad experiments/composition/triples/<ID>_bad.mt` (it will
   print FAIL; that is expected — we only want the logged verdict). Do not iterate on it.

Known gaps (do not spend attempts on them): uninitialised `mut x: T` declarations are not
parsed (initialise instead); `match` on a view needs an explicit `*` (`match *r`); `unbox`
and trait-method calls on a `Box` receiver do not execute in the oracle.

Report: append `<ID>\t<PASS|BLOCKED>\t<attempts>\t<bad verdict: check=... run=...>\t<note>` to
`experiments/composition/triples/_report_<batch>.tsv`. Flag every case where the `_bad`
program got `check: OK` — those are potential soundness holes — and every PASS program you
think should not have needed the workaround you used.
Final message: the table and up to 5 bullets. Only touch `experiments/composition/triples/`
and `experiments/composition/log/`. No `zig build`, no git.
