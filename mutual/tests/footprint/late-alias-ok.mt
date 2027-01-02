// A later argument may move a field the callee neither uses nor returns.
struct P { a: Box<u8>, b: Box<u8> }
fn ra(p: &P, n: u8) -> &Box<u8> { &p.a }
fn main() {
  mut p = P { a: box(1u8), b: box(2u8) }
  v = &p
  r = ra(&*v, {
    t = p.b
    unbox(t)
  })
  print(*r)
}
