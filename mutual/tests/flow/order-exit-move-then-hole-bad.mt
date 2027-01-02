// The condition reads a moved box before the branch leaves the hole behind `r` open.
fn f(r: &mut (Box<u8>, u8)) {
  b = (*r).0
  c = b
  if unbox(b) == 1 { return }
  (*r).0 := c
}

fn main() {
  mut t = (box(1u8), 2u8)
  f(&mut t)
}
