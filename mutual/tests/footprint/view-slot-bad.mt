// Reborrowing through a view stored in a moved tuple reads the moved view slot.
fn keep(x: &u8) {}

fn noop(t: &(&u8, Box<u8>)) {
  q = &*((*t).0)
  keep(q)
}

fn main() {
  x = 1u8
  mut t = (&x, box(2u8))
  s = t
  noop(&t)
  print(*s.0)
}
