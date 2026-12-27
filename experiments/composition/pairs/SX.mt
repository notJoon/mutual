-- pair: SX
-- expect: 42
pub struct Inner { pub v: u32, pub w: u32 }
pub struct Outer { pub inner: Inner, pub n: u32 }
pub fn value(o: &Outer) -> &u32 from o.inner.v = &o.inner.v
fn main() -> u32 {
    mut o = Outer(inner: Inner(v: 40, w: 0), n: 1)
    r = value(&o)
    o.n := 2
    *r + o.n
}
