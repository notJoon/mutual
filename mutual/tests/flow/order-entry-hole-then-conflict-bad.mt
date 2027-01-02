// At one entry place of a footprint call the unrefilled hole is reported before the conflict on the same storage.
struct P { a: Box<u8>, b: u8 }

fn f(t: (&mut P,), x: u8) { print((*t.0).a); print(x) }

fn main() {
  mut p = P { a: box(1u8), b: 2 }
  mut q = P { a: box(3u8), b: 4 }
  mut s = P { a: box(5u8), b: 6 }
  mut t = (&mut p,)
  mut w = &mut s.a
  if true {
    t := (&mut q,)
    old = (*t.0).a
    print(unbox(old))
  } else {
    w := &mut q.a
  }
  f(t, 1u8)
  *w := box(7u8)
}
