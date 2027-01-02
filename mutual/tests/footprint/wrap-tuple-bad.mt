// The opaque components stay opaque through the wrapper, so using both is rejected.
struct D { title: u32, n: u32 }

pub fn split(d: &mut D) -> (&mut u32, &mut u32) { (&mut d.title, &mut d.n) }

fn wrap(d: &mut D) -> (&mut u32, &mut u32) { split(d) }

fn main() {
  mut d = D { title: 1, n: 2 }
  t = wrap(&mut d)
  *(t.0) := 3
  *(t.1) := 4
  print(d)
}
