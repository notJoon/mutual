-- expect: 8
struct S { a: u32 }
trait G { fn bump(&mut self) -> u32 }
instance G for S { fn bump(&mut self) -> u32 { self.a := self.a + 1; self.a } }
view struct H { z: u32, r: &mut S }
fn main() -> u32 { mut s: S = S(a: 7); h: H = H(z: 100, r: &mut s); h.r.bump() }
