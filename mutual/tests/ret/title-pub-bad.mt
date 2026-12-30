// A public function is judged by its signature, so the result borrows the whole argument.
struct H { title: u32 }
struct B { n: u32 }
struct D { header: H, body: B }

pub fn title(d: &D) -> &u32 {
    &d.header.title
}

fn main() {
    mut d = D { header: H { title: 3 }, body: B { n: 0 } }
    t = title(&d)
    d.body.n := 1
    print(*t)
}
