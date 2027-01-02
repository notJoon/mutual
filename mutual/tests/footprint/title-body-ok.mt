// A title view taken through a helper coexists with an exclusive view of the body (E1).
struct H { title: u32 }
struct B { n: u32 }
struct D { header: H, body: B }

fn title(d: &D) -> &u32 { &d.header.title }

fn main() {
  mut d = D { header: H { title: 3 }, body: B { n: 0 } }
  b = &mut d.body
  t = title(&d)
  b.n := 1
  print(*t)
  print(d.body.n)
}
