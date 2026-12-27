-- pair: TO
-- expect: 42
struct P { x: u32 }
trait Make<t> { fn make(src: &t, dst: &out u32) }
instance Make<P> {
    fn make(src: &P, dst: &out u32) {
        *dst := src.x * 2
    }
}
fn main() -> u32 {
    p = P(x: 21)
    mut r: u32 = 0
    p.make(&out r)
    r
}
