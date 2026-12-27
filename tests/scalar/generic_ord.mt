fn lt<t: Ord>(a: t, b: t) -> bool = a < b
fn max<t: Ord>(a: t, b: t) -> t { if a < b { b } else { a } }
fn main() -> u32 {
    a: i8 = -1
    b: i8 = 1
    c: u8 = 255
    d: u8 = 1
    mut r: u32 = 0
    if lt(a, b) { r += 1 }
    if lt(d, c) { r += 2 }
    r + max(r, 7) * 100
}
