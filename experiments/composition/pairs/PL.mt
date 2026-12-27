-- pair: PL
-- expect: 42
linear struct P { a: u32, b: u32 }
fn bump(x: &mut u32) {
    *x := *x + 1
}
fn close(p: P) -> u32 {
    P(a: a, b: b) = p
    a + b
}
fn main() -> u32 {
    mut p = P(a: 20, b: 20)
    ra = &mut p.a
    bump(&mut p.b)
    bump(&mut ra)
    close(p)
}
