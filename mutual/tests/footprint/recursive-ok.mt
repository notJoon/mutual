// In a recursive group the footprint grows to every field the group writes, and no further.
struct D { a: u8, b: u8, c: u8 }

fn f(d: &mut D, k: u8) {
  if k == 0 { d.a := 1 } else { g(d, k - 1) }
}

fn g(d: &mut D, k: u8) {
  d.b := 1
  f(d, k)
}

fn main() {
  mut d = D { a: 0, b: 0, c: 3 }
  w = &d.c
  f(&mut d, 2)
  print(*w)
}
