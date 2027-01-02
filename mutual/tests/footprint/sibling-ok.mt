// Two slots over one place are fine when their footprints do not conflict.
struct S { a: u8, b: u8 }

fn f(x: &u8, s: &mut S) { s.b := *x + s.b }

fn main() {
  mut s = S { a: 1, b: 2 }
  f(&s.a, &mut s)
  print(s)
}
