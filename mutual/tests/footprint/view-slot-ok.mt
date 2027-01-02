// A callee that reborrows through a stored view may run after another component moved.
fn peek(t: &(&u8, Box<u8>)) -> u8 {
  q = &*((*t).0)
  *q
}

fn main() {
  x = 1u8
  mut t = (&x, box(2u8))
  b = t.1
  print(peek(&t))
  print(unbox(b))
}
