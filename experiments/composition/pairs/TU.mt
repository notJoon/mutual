-- pair: TU
-- expect: 42
struct P { a: u32, b: u32 }
trait Split<t> {
    fn split(x: &t) -> (u32, u32)
}
instance Split<P> {
    fn split(x: &P) -> (u32, u32) {
        (x.a, x.b)
    }
}
fn main() -> u32 {
    p = P(a: 40, b: 2)
    (x, y) = p.split()
    x + y
}
