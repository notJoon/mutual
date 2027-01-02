// Reading the other component does not use the view in `t.0`; the slot is dead as soon as it
// is defined.
struct X { a: u8, b: u8 }

fn main() {
  x = X { a: 1, b: 2 }
  t = (&x.a, 1u8)
  print(t.1)
}
