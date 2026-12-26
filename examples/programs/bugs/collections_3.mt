-- bad diagnostic (CLI): diagnostics are written at file offset 0 instead of the current
-- offset, so they clobber earlier output when stdout/stderr go to a regular file.
-- repro: { echo 0123456789012345678901234567890123456789; mutualc check THIS; } > log 2>&1
-- expected: the echo line followed by the diagnostic. actual: the echo line is overwritten.
fn main() -> u32 { nope }
