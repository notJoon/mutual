-- expect: 5
fn main() -> u32 {
  f = (mut x: u32) -> { x := x + 1; x }
  f(4)
}
