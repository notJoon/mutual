// The entry check of a footprint call sees an owner move carried around the loop.
struct P { a: Box<u8>, b: u8 }

fn read_a(p: &P) { print((*p).a) }

fn main() {
  mut p = P { a: box(1u8), b: 2 }
  mut i = 0u8
  while i < 2 {
    read_a(&p)
    t = p.a
    print(unbox(t))
    i := i + 1
  }
}
