// An exclusive result formed after a shared slot was only read during the call.
struct D { a: u8, b: u8, c: u8 }
fn f(x: &D, y: &mut D) -> &mut u8 { print(x.a); &mut y.a }
fn main() {
  mut d = D { a: 1, b: 2, c: 3 }
  r = f(&d, &mut d)
  *r := 5
  print(d)
}
