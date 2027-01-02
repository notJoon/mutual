// After moving one field out, a method that uses only the other field can be called.
struct P { a: Box<u8>, b: u32 }

impl P {
  fn show_b(&self) { print(self.b) }
}

fn main() {
  mut p = P { a: box(1u8), b: 2 }
  t = p.a
  p.show_b()
  print(unbox(t))
}
