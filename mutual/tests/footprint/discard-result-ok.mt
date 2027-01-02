// The components of a dropped tuple result are still formed in order; distinct places are fine.
struct D { title: u32, n: u32 }

fn both(x: &mut D, y: &mut D) -> (&mut u32, &mut u32) { (&mut x.title, &mut y.title) }

fn main() {
  mut d = D { title: 1, n: 2 }
  mut e = D { title: 3, n: 4 }
  both(&mut d, &mut e)
  print(d)
  print(e)
}
