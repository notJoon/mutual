// A result formed from one slot after another slot wrote the same place only during the call.
struct D { a: u8, b: u8, c: u8 }
fn f(x: &mut D, y: &D) -> &u8 { x.a := 1; &y.a }
fn main() {
  mut d = D { a: 1, b: 2, c: 3 }
  r = f(&mut d, &d)
  print(*r)
}
