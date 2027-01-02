// Two opaque components of one public call may alias, so writing through one while the other
// is live is rejected.
struct D { title: u32, n: u32 }

pub fn split(d: &mut D) -> (&mut u32, &mut u32) { (&mut d.title, &mut d.n) }

fn main() {
  mut d = D { title: 1, n: 2 }
  t = split(&mut d)
  *(t.0) := 3
  *(t.1) := 4
  print(d)
}
