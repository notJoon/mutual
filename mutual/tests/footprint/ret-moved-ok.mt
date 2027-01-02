// A helper that reads nothing but returns a view of an unmoved field can be called.
struct P { a: Box<u8>, b: u32 }

fn get_b(p: &P) -> &u32 { &p.b }

fn main() {
  mut p = P { a: box(1u8), b: 2 }
  t = p.a
  r = get_b(&p)
  print(*r)
  print(unbox(t))
}
