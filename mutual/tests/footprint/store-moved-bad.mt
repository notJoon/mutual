// Spec §5 condition 3: storing into a moved field is fine inline but not through a call.
struct P { a: Box<u8>, b: u32 }

impl P {
  fn reset_a(&mut self) { self.a := box(0u8) }
}

fn main() {
  mut p = P { a: box(1u8), b: 2 }
  t = p.a
  p.reset_a()
  print(unbox(t))
  print(p)
}
