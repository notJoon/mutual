// A closure call has no summary; its tuple result holds opaque views of every argument, and one
// component can be used.
fn main() {
  mut a = 1u8
  mut b = 2u8
  f = (x: &mut u8, y: &mut u8) -> (x, y)
  (p, _) = f(&mut a, &mut b)
  *p := 3
  print(a)
  print(b)
}
