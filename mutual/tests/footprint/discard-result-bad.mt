// Forming the second component conflicts with the first even though the result is dropped, as
// `(&mut d.title, &mut d.title)` written inline would.
struct D { title: u32, n: u32 }

fn both(x: &mut D, y: &mut D) -> (&mut u32, &mut u32) { (&mut x.title, &mut y.title) }

fn main() {
  mut d = D { title: 1, n: 2 }
  both(&mut d, &mut d)
  print(d)
}
