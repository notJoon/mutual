// A title view taken through another view still points only at the title.
struct H { title: u32 }
struct B { n: u32 }
struct D { header: H, body: B }

fn title(d: &D) -> &u32 {
    &d.header.title
}

fn main() {
    mut d = D { header: H { title: 3 }, body: B { n: 0 } }
    v = &d
    t = title(v)
    d.body.n := 1
    print(*t)
}
