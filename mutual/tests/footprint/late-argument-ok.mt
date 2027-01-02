// A later argument may move the returned field if it refills it before the call.
struct P { a: Box<u8>, b: u8 }
fn get_a(p: &P, n: u8) -> &Box<u8> { &p.a }
fn main() {
  mut p = P { a: box(1u8), b: 2 }
  r = get_a(&p, {
    t = p.a
    print(unbox(t))
    p.a := box(9u8)
    3
  })
  print(*r)
}
