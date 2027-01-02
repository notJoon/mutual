// Both components of a closure's tuple result may point into either argument, so using both is
// rejected.
fn main() {
  mut a = 1u8
  mut b = 2u8
  f = (x: &mut u8, y: &mut u8) -> (x, y)
  t = f(&mut a, &mut b)
  *(t.0) := 3
  *(t.1) := 4
  print(a)
}
