// A later argument that moves the returned field leaves the result pointing at nothing.
struct P { a: Box<u8>, b: u8 }
fn get_a(p: &P, n: u8) -> &Box<u8> { &p.a }
fn main() {
  mut p = P { a: box(1u8), b: 2 }
  r = get_a(&p, {
    t = p.a
    print(unbox(t))
    3
  })
  print(*r)
}
