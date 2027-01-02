// A helper that also reads the body conflicts with the exclusive body view.
struct H { title: u32 }
struct B { n: u32 }
struct D { header: H, body: B }

fn title(d: &D) -> &u32 {
  print(d.body.n)
  &d.header.title
}

fn main() {
  mut d = D { header: H { title: 3 }, body: B { n: 0 } }
  b = &mut d.body
  t = title(&d)
  b.n := 1
  print(*t)
  print(d.body.n)
}
