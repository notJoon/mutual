-- expect: 3
fn main() -> u32 {
  a: u32 = 100
  b: u32 = 200
  f = ((a, b): (u32, u32)) -> a + b
  f((1, 2))
}
