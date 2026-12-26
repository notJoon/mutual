-- WRONG REJECTION (type_mismatch).
-- Expected: integer literals take their type from the annotation (grammar rule 26:
-- literal types come from unification, there is no default type). Run value 0.
-- Actual: `error[type_mismatch]` at the array literal. Scalars (`v: usize = 0`) work,
-- and so does `[a, 0]` with `a: usize`. The same happens for any non-u32 integer
-- array, tuples `(usize, usize) = (0, 0)` and fields `S(v: [0, 0])`.
fn main() -> u32 {
    v: [usize; 2] = [0, 0]
    x: usize = v[0]
    if x == 0 { 0 } else { 1 }
}
