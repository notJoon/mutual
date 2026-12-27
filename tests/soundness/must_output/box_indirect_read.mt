struct H { v: u32 }
fn rd(b: &Box<H>, n: u32) -> u32 {
  mut s: u32 = 0
  mut i: u32 = 0
  while i < n { s := s *% 31 +% b.v *% i; i := i + 1 }
  s +% b.v
}
fn main() -> u32 {
  mut b = box(H(v: 3))
  b.v := 10
  x = rd(&b, 1)
  b.v := 20
  x + b.v
}
