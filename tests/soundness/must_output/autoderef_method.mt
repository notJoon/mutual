-- expect: 7
struct S { a: u32 }
fn get(s: &S) -> u32 = s.a
fn main() -> u32 {
  s = S(a: 7)
  r = &s
  rr = &r
  rr.get()
}
