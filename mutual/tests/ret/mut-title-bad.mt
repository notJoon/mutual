// An exclusive title view forbids reading the title while it is live.
struct H { title: u32 }
struct B { n: u32 }
struct D { header: H, body: B }

fn title_mut(d: &mut D) -> &mut u32 {
    &mut d.header.title
}

fn main() {
    mut d = D { header: H { title: 3 }, body: B { n: 0 } }
    r = title_mut(&mut d)
    print(d.header.title)
    *r := 7
}
