// Within one step the operands are checked in order: the conflicting read of `x` comes first.
fn main() {
  mut x = 1u8
  r = &mut x
  n = box(2u8)
  m = n
  t = (x, n)
  *r := 2
  print(unbox(m))
}
