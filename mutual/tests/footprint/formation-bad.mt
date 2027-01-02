// Forming the returned exclusive view conflicts with a live view of that field, as inline.
struct D { title: u32, n: u32 }

fn title_mut(d: &mut D) -> &mut u32 { &mut d.title }

fn main() {
  mut d = D { title: 1, n: 2 }
  s = &d.title
  r = title_mut(&mut d)
  print(*s)
  *r := 3
  print(d)
}
