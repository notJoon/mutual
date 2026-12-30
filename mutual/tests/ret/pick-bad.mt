// A result that may point at either field protects both.
struct H { title: u32 }
struct B { n: u32 }
struct D { header: H, body: B }

fn pick(d: &D, c: bool) -> &u32 {
    if c { &d.header.title } else { &d.body.n }
}

fn main() {
    mut d = D { header: H { title: 3 }, body: B { n: 0 } }
    t = pick(&d, true)
    d.body.n := 1
    print(*t)
}
