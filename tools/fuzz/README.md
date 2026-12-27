# Differential fuzzing

`zig build fuzz` (options `-Dfuzz-seeds=N`, `-Dfuzz-from=S`) generates random well-typed programs
with `gen.py` and runs each one through `fuzz.py`:

- `check`, then the interpreter (`run`) as the reference value;
- `emit-llvm`, the LLVM verifier (`clang -cc1`; the clang driver skips it for IR input);
- native code at `-O0` and `-O2`, which must print the same value or trap where the interpreter trapped;
- a metamorphic twin (`GEN_MONO=1`: generic types written out per instance) that must agree.

A finding prints its verdict and the program path, and the step fails. `REJECT` (the checker
refused a generated program) is not a finding but points at a generator or inference gap.

Reduce a finding before turning it into a regression test under `tests/soundness/must_output/`:

    python3 tools/fuzz/reduce.py OUT/g42.mt small.mt './pred.sh'

`pred.sh` receives the candidate path as `$1` and exits 0 while the program is still interesting,
e.g. `python3 tools/fuzz/fuzz.py --mutualc zig-out/bin/mutualc --judge "$1" | grep -q MISMATCH`.

When a feature reaches native code, add it to `gen.py` in the same change.
