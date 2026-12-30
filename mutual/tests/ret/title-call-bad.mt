// Extracting the title view still protects the title.
struct H { title: u32 }
struct B { n: u32 }
struct D { header: H, body: B }

fn title(d: &D) -> &u32 {
    &d.header.title
}

fn main() {
    mut d = D { header: H { title: 3 }, body: B { n: 0 } }
    t = title(&d)
    d.header.title := 1
    print(*t)
}
