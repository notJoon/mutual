// A private function called through a function value is judged like a public one.
struct H { title: u32, sub: u32 }
struct B { n: u32 }
struct D { header: H, body: B }

fn title(d: &D) -> &u32 {
    &d.header.title
}

fn main() {
    mut d = D { header: H { title: 3, sub: 4 }, body: B { n: 0 } }
    f = title
    t = f(&d)
    d.body.n := 1
    print(*t)
}
