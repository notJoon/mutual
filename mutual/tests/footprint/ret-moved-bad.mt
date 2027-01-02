// A helper with an empty footprint still cannot return a view of a moved field.
struct P { a: Box<u8>, b: u32 }

fn get_a(p: &P) -> &Box<u8> { &p.a }

fn main() {
  mut p = P { a: box(1u8), b: 2 }
  t = p.a
  r = get_a(&p)
  print(*r)
  print(unbox(t))
}
