// A callee that moves a field out and puts it back touches only that field (need_movePath).
struct P { a: Box<u8>, b: u32 }

fn cycle(p: &mut P) {
  x = p.a
  p.a := x
}

fn main() {
  mut p = P { a: box(1u8), b: 2 }
  w = &p.b
  cycle(&mut p)
  print(*w)
}
