// A shared slot reads and an exclusive slot writes the same place inside the callee; the call is rejected.
struct D { a: u8, b: u8, c: u8 }
fn f(x: &D, y: &mut D) -> &mut u8 {
  print(x.a)
  y.a := 2
  &mut y.a
}
fn main() {
  mut d = D { a: 1, b: 2, c: 3 }
  r = f(&d, &mut d)
  *r := 5
  print(d)
}
