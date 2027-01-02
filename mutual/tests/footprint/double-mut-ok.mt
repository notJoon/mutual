// Two exclusive slots over one place are fine when the callee writes disjoint fields.
struct S { a: u8, b: u8 }

fn f(x: &mut S, y: &mut S) {
  x.a := 5
  y.b := 6
}

fn main() {
  mut s = S { a: 1, b: 2 }
  f(&mut s, &mut s)
  print(s)
}
