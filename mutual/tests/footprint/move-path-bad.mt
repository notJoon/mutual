// The moved and restored field is held by a live view.
struct P { a: Box<u8>, b: u32 }

fn cycle(p: &mut P) {
  x = p.a
  p.a := x
}

fn main() {
  mut p = P { a: box(1u8), b: 2 }
  w = &p.a
  cycle(&mut p)
  print(*w)
}
