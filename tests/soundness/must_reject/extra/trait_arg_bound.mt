trait Show<a, b> { fn show(x: &a, y: &b) -> u32 }
instance<b: Copy> Show<u32, b> { fn show(x: &u32, y: &b) -> u32 = 1 }
fn g<a: Show<Box<u32>>>(x: &a) -> u32 {
  y = box(5)
  x.show(&y)
}
fn main() -> u32 {
  x: u32 = 0
  g(&x)
}
