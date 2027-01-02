// Both exclusive slots write the same field.
struct S { a: u8, b: u8 }

fn f(x: &mut S, y: &mut S) {
  x.a := 5
  y.a := 6
}

fn main() {
  mut s = S { a: 1, b: 2 }
  f(&mut s, &mut s)
  print(s)
}
