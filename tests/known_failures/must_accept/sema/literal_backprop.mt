-- WRONG REJECTION (type_mismatch).
-- Expected: the type of `v`'s literal is decided by its later use as usize
-- (grammar rule 26: no default literal type). Run value 0.
-- Actual: `error[type_mismatch]` at `x: usize = v`; the literal seems to default
-- to u32 at the binding. This is probably the same root cause as diff_1.
fn main() -> u32 {
    v = 0
    x: usize = v
    if x == 0 { 0 } else { 1 }
}
