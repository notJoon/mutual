// A method may write a field other than the moved one; the caller refills the moved field.
struct P { a: Box<u8>, b: u32 }

impl P {
  fn reset_b(&mut self) { self.b := 0 }
}

fn main() {
  mut p = P { a: box(1u8), b: 2 }
  t = p.a
  p.reset_b()
  p.a := t
  print(p)
}
