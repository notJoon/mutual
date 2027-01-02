// Two slots that read and write the same place inside the callee break condition 4; the call is rejected.
struct D { a: u8, b: u8, c: u8 }
fn f(x: &mut D, y: &D) -> &u8 {
  x.a := 1
  print(y.a)
  &y.a
}
fn main() {
  mut d = D { a: 1, b: 2, c: 3 }
  r = f(&mut d, &d)
  print(*r)
}
