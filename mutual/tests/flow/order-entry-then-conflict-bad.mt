// At a footprint call the entry places of the first argument are checked before the footprint conflict of the second.
struct P { a: Box<u8>, b: u8 }

fn f(t: (&mut P,), u: (&P,)) { print((*t.0).a); print((*u.0).b) }

fn main() {
  mut p = P { a: box(1u8), b: 2 }
  mut q = P { a: box(3u8), b: 4 }
  mut s = P { a: box(5u8), b: 6 }
  mut r = P { a: box(7u8), b: 8 }
  t = (&mut p,)
  old = (*t.0).a
  print(unbox(old))
  mut u = (&q,)
  mut w = &mut r.b
  if true {
    u := (&s,)
  } else {
    w := &mut s.b
  }
  f(t, u)
  *w := 9u8
}
