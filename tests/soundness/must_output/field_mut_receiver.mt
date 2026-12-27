-- expect: 8
struct S { a: u32 }
trait G<t> { fn bump(obj: &mut t) -> u32 }
instance G<S> { fn bump(obj: &mut S) -> u32 { obj.a := obj.a + 1; obj.a } }
view struct H { z: u32, r: &mut S }
fn main() -> u32 { mut s: S = S(a: 7); h: H = H(z: 100, r: &mut s); h.r.bump() }
