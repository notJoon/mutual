// A view the closure body never uses is reported where the closure is checked, before a later conflict outside.
fn main() {
  f = (n: u8) -> { mut y = n; s = &mut y; y }
  mut x = 1u8
  r = &mut x
  x := 2
  *r := 3
  print(f(1u8))
}
