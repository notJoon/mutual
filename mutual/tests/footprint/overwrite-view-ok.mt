// Each definition of a rebound view is read before the next one replaces it.
struct X { a: u8, b: u8 }

fn main() {
  x = X { a: 1, b: 2 }
  mut r = &x.a
  print(*r)
  r := &x.b
  print(*r)
}
