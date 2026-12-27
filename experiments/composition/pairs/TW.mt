-- pair: TW
-- expect: 42
struct C { n: u32 }
trait Tick<t> { fn tick(c: &mut t) -> bool }
instance Tick<C> {
    fn tick(c: &mut C) -> bool {
        c.n := c.n + 1
        c.n < 7
    }
}
fn main() -> u32 {
    mut c = C(n: 0)
    mut s: u32 = 6
    while c.tick() {
        s := s + 6
    }
    s
}
