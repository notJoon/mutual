// A callee that reborrows through a stored view may run after another component moved.
fn keep(x: &u8) {}

fn noop(t: &(&u8, Box<u8>)) {
  q = &*((*t).0)
  keep(q)
}

fn main() {
  x = 1u8
  mut t = (&x, box(2u8))
  b = t.1
  noop(&t)
  print(unbox(b))
}
