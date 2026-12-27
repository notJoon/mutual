-- pair: GT
-- expect: 42
struct Wrap<t> { v: t, n: u32 }
trait Count { fn count(&self) -> u32 }
instance<t> Count for Wrap<t> {
    fn count(&self) -> u32 { self.n }
}
fn main() -> u32 {
    a = Wrap(v: true, n: 40)
    b = Wrap(v: 7, n: 2)
    a.count() + b.count()
}
