-- pair: TP
-- expect: 42
struct Counter { n: u32 }
struct Both { a: Counter, b: Counter }
trait Tick<t> {
    fn tick(x: &mut t)
}
instance Tick<Counter> {
    fn tick(x: &mut Counter) {
        x.n := x.n + 1
    }
}
fn main() -> u32 {
    mut s = Both(a: Counter(n: 10), b: Counter(n: 29))
    ra = &mut s.a
    s.b.tick()
    ra.tick()
    ra.tick()
    s.a.n + s.b.n
}
