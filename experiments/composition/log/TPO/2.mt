-- pair: TPO
-- expect: 42
struct P { a: u32, b: u32 }
trait Split<t> { fn split(x: &t, res: &out u32) }
instance Split<u32> {
    fn split(x: &u32, res: &out u32) {
        *res := *x * 2
    }
}
fn main() -> u32 {
    mut p = P(a: 14, b: 0)
    ra = &p.a
    split(ra, &out p.b)
    *ra + p.b
}
