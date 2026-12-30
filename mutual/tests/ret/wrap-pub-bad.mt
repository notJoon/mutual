// The public callee may return any part of the header, so the whole header stays borrowed.
struct H { title: u32, sub: u32 }
struct B { n: u32 }
struct D { header: H, body: B }

pub fn sub(h: &H) -> &u32 {
    &h.title
}

fn wrap(d: &D) -> &u32 {
    sub(&d.header)
}

fn main() {
    mut d = D { header: H { title: 3, sub: 4 }, body: B { n: 0 } }
    t = wrap(&d)
    d.header.sub := 1
    print(*t)
}
