-- expected: run: 3. actual: unsupported_feature (binary) for `<` through an `Ord` bound.
fn lt<t: Ord>(a: t, b: t) -> bool { a < b }
fn main() -> u32 {
    a: u32 = 1
    if lt(a, 2) { 3 } else { 0 }
}
