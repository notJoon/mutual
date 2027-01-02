// At one place the initialization check runs before the conflict check: `x` is partially moved and borrowed.
struct Pair { a: Box<u8>, b: u8 }

fn main() {
  mut x = Pair { a: box(1), b: 2 }
  old = x.a
  w = &x.b
  r = &mut x
  print(*w)
  print((*r).b)
  print(unbox(old))
}
