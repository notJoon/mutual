-- pair: GT
-- expect: 42
struct Wrap<t> { v: t, n: u32 }
trait Count<s> { fn count(x: &s) -> u32 }
instance<t> Count<Wrap<t>> {
    fn count(x: &Wrap<t>) -> u32 { x.n }
}
fn main() -> u32 {
    a = Wrap(v: true, n: 40)
    b = Wrap(v: 7, n: 2)
    a.count() + b.count()
}
