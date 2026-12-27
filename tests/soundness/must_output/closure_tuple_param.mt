-- expect: 3
fn main() -> u32 {
  f = ((a, b): (u32, u32)) -> a + b
  f((1, 2))
}
