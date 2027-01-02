// A public callee's tuple result holds opaque views of the argument; using one component is
// fine once the other is dropped.
struct D { title: u32, n: u32 }

pub fn split(d: &mut D) -> (&mut u32, &mut u32) { (&mut d.title, &mut d.n) }

fn main() {
  mut d = D { title: 1, n: 2 }
  (a, _) = split(&mut d)
  *a := 3
  print(d)
}
