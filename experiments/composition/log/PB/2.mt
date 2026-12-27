-- pair: PB
-- expect: 42
struct P { a: u32, b: u32 }
fn bump(x: &mut u32, by: u32) {
    *x := *x + by
}
fn main() -> u32 {
    mut p = box(P(a: 10, b: 20))
    q = &mut *p
    ra = &mut q.a
    bump(&mut q.b, 5)
    bump(&mut *ra, 7)
    p.a + p.b
}
