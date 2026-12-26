-- expected: check OK, run 1 (literals take their type from unification, rule 26)
-- status: fixed by a compiler rebuild during this session (2026-12-27 01:46)
-- actual (earlier build): error[type_mismatch]; integer literals inside an array literal ignore the
-- expected element type unless it is u32 (also in call arguments and constructor fields)
fn main() -> u32 {
    a: [u64; 2] = [0, 0]
    if a[0] == 0 { 1 } else { 2 }
}
