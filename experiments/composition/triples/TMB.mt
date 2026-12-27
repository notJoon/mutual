-- pair: TMB
-- expect: 42
struct C { n: u32 }
trait Bump<t> { fn bump(x: &mut t, by: u32) }
instance Bump<C> {
    fn bump(x: &mut C, by: u32) { x.n := x.n + by }
}
fn drive(c: &mut C) {
    c.bump(20)
    c.bump(22)
}
fn main() -> u32 {
    mut b = box(C(n: 0))
    drive(&mut *b)
    b.n
}
