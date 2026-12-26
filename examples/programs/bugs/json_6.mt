-- expected: run: 3 (rule 26: a literal's type comes from unification).
-- actual: type_mismatch at `b: u8 = a[0]`.
fn main() -> u32 {
    a = [97]
    b: u8 = a[0]
    3
}
