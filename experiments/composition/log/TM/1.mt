-- pair: TM
-- expect: 42
struct C { n: u32 }
trait Bump<t> { fn bump(x: &mut t, by: u32) }
instance Bump<C> {
    fn bump(x: &mut C, by: u32) { x.n := x.n + by }
}
fn main() -> u32 {
    mut c = C(n: 30)
    c.bump(5)
    c.bump(7)
    c.n
}
