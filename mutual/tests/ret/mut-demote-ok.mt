// An exclusive result can be passed where a shared view is expected.
struct H { title: u32 }
struct B { n: u32 }
struct D { header: H, body: B }

fn title_mut(d: &mut D) -> &mut u32 {
    &mut d.header.title
}

fn show(x: &u32) {
    print(*x)
}

fn main() {
    mut d = D { header: H { title: 3 }, body: B { n: 0 } }
    r = title_mut(&mut d)
    show(r)
    d.body.n := 1
    *r := 4
    print(d.header.title)
}
