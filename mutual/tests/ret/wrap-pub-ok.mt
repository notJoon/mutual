// A private wrapper around a public function borrows only the place it passed to it.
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
    d.body.n := 1
    print(*t)
}
