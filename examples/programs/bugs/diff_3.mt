-- WRONG REJECTION (type_mismatch).
-- Expected: run value 0; the literal branch unifies with the usize branch.
-- Actual: "`if` and `else` branch types do not match" plus a mismatch at `y`,
-- for either branch order. Annotating `s: usize = if ...` works around it.
fn main() -> u32 {
    a: usize = 1
    s = if a == 0 { a } else { 0 }
    y: usize = s
    if y == 0 { 0 } else { 1 }
}
