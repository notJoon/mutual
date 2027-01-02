// A view the closure body never uses is reported where the closure is checked, before a later move error outside.
fn main() {
  f = (n: u8) -> { mut x = n; r = &mut x; x }
  a = box(1u8)
  b = a
  print(unbox(a))
  print(f(1u8))
}
