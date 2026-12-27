-- pair: TB
-- expect: 42
struct C { n: u32 }
trait Step<t> {
    fn step(x: &mut t)
    fn read(x: &t) -> u32
}
instance Step<C> {
    fn step(x: &mut C) {
        x.n := x.n + 1
    }
    fn read(x: &C) -> u32 {
        x.n
    }
}
fn main() -> u32 {
    mut b = box(C(n: 40))
    c = &mut *b
    c.step()
    c.step()
    c.read()
}
