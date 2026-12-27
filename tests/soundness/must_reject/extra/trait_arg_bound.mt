trait Show<b> { fn show(&self, y: &b) -> u32 }
instance<b: Copy> Show<b> for u32 { fn show(&self, y: &b) -> u32 = 1 }
fn g<a: Show<Box<u32>>>(x: &a) -> u32 {
  y = box(5)
  x.show(&y)
}
fn main() -> u32 {
  x: u32 = 0
  g(&x)
}
