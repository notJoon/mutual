// A view that is formed and never used is an error, so a call cannot skip the formation check.
struct P { a: Box<u8>, b: u8 }

fn bo(p: &mut P) {
  r = &mut p.a
}

fn main() {
  mut p = P { a: box(1u8), b: 2 }
  bo(&mut p)
  print(p)
}
