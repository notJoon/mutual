-- pair: TP
-- expect: 42
struct Counter { n: u32 }
struct Both { a: Counter, b: Counter }
trait Tick {
    fn tick(&mut self)
}
instance Tick for Counter {
    fn tick(&mut self) {
        self.n := self.n + 1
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
