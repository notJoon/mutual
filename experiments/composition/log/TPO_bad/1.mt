-- pair: TPO_bad
-- expect: reject
-- why: The &out argument writes p.a while the shared view ra of p.a is the live receiver.
struct P { a: u32, b: u32 }
trait Split { fn split(&self, res: &out u32) }
instance Split for u32 {
    fn split(&self, res: &out u32) {
        *res := *self * 2
    }
}
fn main() -> u32 {
    mut p = P(a: 14, b: 0)
    ra = &p.a
    ra.split(&out p.a)
    *ra + p.b
}
