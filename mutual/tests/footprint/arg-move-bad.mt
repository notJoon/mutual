// The callee reads the field the argument moved.
struct S { n: i32, b: Box<u8> }

impl S {
  fn set(&mut self, v: i32) {
    print(self.b)
    self.n := v
  }
}

fn main() {
  mut s = S { n: 1, b: box(2u8) }
  s.set({
    t = s.b
    print(unbox(t))
    3
  })
  s.b := box(4u8)
  print(s)
}
