// An argument may move a field the callee never uses; the caller refills it afterwards.
struct S { n: i32, b: Box<u8> }

impl S {
  fn set(&mut self, v: i32) { self.n := v }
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
