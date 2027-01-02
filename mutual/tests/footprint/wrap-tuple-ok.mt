// A private wrapper returns the opaque components of a public call; the caller does not form
// them, so the call is accepted and one component can be used.
struct D { title: u32, n: u32 }

pub fn split(d: &mut D) -> (&mut u32, &mut u32) { (&mut d.title, &mut d.n) }

fn wrap(d: &mut D) -> (&mut u32, &mut u32) { split(d) }

fn main() {
  mut d = D { title: 1, n: 2 }
  (a, _) = wrap(&mut d)
  *a := 3
  print(d)
}
