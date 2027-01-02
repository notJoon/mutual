// Without the refill the returned view would point at the moved field.
struct P { a: Box<u8>, b: u8 }

fn get_a(p: &P, n: u8) -> &Box<u8> { &p.a }

fn f(v: &mut P) {
  w = &mut *v
  t = w.a
  r = get_a(&*w, 3)
  print(unbox(t))
  print(*r)
}

fn main() {
  mut p = P { a: box(1u8), b: 2 }
  f(&mut p)
}
