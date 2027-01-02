// A view formed in a body is used, so its access is part of the footprint.
struct P { a: Box<u8>, b: u8 }

fn bo(p: &mut P) {
  r = &mut p.a
  *r := box(3u8)
}

fn main() {
  mut p = P { a: box(1u8), b: 2 }
  bo(&mut p)
  print(p)
}
