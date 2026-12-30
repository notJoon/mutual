// Chained private calls and a sub-place argument keep the precise origin.
struct H { title: u32, sub: u32 }
struct B { n: u32 }
struct D { header: H, body: B }

fn header(d: &D) -> &H {
    &d.header
}

fn title(h: &H) -> &u32 {
    &h.title
}

fn main() {
    mut d = D { header: H { title: 3, sub: 4 }, body: B { n: 0 } }
    t = title(header(&d))
    u = title(&d.header)
    d.body.n := 1
    d.header.sub := 2
    print(*t)
    print(*u)
}
