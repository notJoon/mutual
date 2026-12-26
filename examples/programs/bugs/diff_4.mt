-- TOOL BUG (CLI output), not a language bug.
-- `(echo AAAAAAAA; zig-out/bin/mutualc run this.mt) > o.txt` should leave
-- "AAAAAAAA\n0\n" in o.txt. Actual: mutualc writes at file offset 0 and
-- overwrites the start of the file ("0\nAAAAAA\n"), stderr diagnostics too
-- with `2>&1`. It looks like positional writes; pipes (`| cat`) are fine.
fn main() -> u32 {
    0
}
