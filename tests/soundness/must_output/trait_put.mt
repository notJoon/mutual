trait Put<b> { fn put(&self, d: &mut b, s: &b) -> u32 }
instance<b: Copy> Put<b> for u32 { fn put(&self, d: &mut b, s: &b) -> u32 { *d := *s; 0 } }
fn g<a: Put<u64>>(x: &a) -> u64 {
  mut d: u64 = 1
  s: u64 = 42
  _ = x.put(&mut d, &s)
  d
}
fn main() -> u64 {
  x: u32 = 0
  g(&x)
}
