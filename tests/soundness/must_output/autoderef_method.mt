-- expect: 7
struct S { a: u32 }
impl S {
    fn get(&self) -> u32 = self.a
}
fn main() -> u32 {
  s = S(a: 7)
  r = &s
  rr = &r
  rr.get()
}
