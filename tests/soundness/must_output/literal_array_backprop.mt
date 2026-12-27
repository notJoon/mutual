-- expected: run: 3 (rule 26: a literal's type comes from unification).
fn main() -> u32 {
    a = [97]
    b: u8 = a[0]
    3
}
