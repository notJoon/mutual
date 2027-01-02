// A view stored in a tuple component is used, so the binding is fine.
struct X { a: u8, b: u8 }

fn main() {
  x = X { a: 1, b: 2 }
  t = (&x.a, 1u8)
  print(*(t.0) + t.1)
}
