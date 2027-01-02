// The same holds when the shared argument reborrows a named view.
struct P { a: Box<u8> }
fn ra(p: &P, n: u8) -> &Box<u8> { &p.a }
fn main() {
  mut p = P { a: box(1u8) }
  v = &p
  r = ra(&*v, {
    t = p.a
    unbox(t)
  })
  print(*r)
}
