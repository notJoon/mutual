// The first view is replaced before it is read, so that definition is never used.
struct X { a: u8, b: u8 }

fn main() {
  x = X { a: 1, b: 2 }
  mut r = &x.a
  r := &x.b
  print(*r)
}
