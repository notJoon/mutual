fn lt<t: Ord>(a: t, b: t) -> bool = a < b
fn max<t: Ord>(a: t, b: t) -> t { if a < b { b } else { a } }
struct W<t> { v: t }
fn wlt<t: Ord>(x: &W<t>, y: &W<t>) -> bool = x.v < y.v
fn main() -> u32 {
    a: i8 = -1
    b: i8 = 1
    c: u8 = 255
    d: u8 = 1
    e: i32 = -5
    f: u32 = 3
    mut r: u32 = 0
    if lt(a, b) { r += 1 }
    if lt(d, c) { r += 2 }
    if lt(false, true) { r += 4 }
    if lt('a', 'b') { r += 8 }
    if lt(e, 0) { r += 16 }
    if not lt(f, 2) { r += 32 }
    w1 = W(v: e)
    two: i32 = 2
    w2 = W(v: two)
    r + max(f, 7) * 100 + (if wlt(&w1, &w2) { 1000 } else { 0 })
}
