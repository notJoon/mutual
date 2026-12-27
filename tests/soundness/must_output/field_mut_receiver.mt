-- expect: 8
type S(a: u32)
trait G { fn bump(self: &mut Self) -> u32 }
instance G<S> { fn bump(self: &mut S) -> u32 { self.a := self.a + 1; self.a } }
view type H(z: u32, r: &mut S)
fn main() -> u32 { mut s: S = S(a: 7); h: H = H(z: 100, r: &mut s); h.r.bump() }
