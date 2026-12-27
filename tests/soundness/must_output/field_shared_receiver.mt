-- expect: 7
type S(a: u32)
trait G<t> { fn get(obj: &t) -> u32 }
instance G<S> { fn get(obj: &S) -> u32 = obj.a }
view type H(z: u32, r: &mut S)
fn main() -> u32 { mut s: S = S(a: 7); h: H = H(z: 100, r: &mut s); h.r.get() }
