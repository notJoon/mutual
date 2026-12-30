// A method returning a view of its receiver borrows only that field.
struct H { title: u32, sub: u32 }
struct B { n: u32 }
struct D { header: H, body: B }

impl D {
    fn title(&self) -> &u32 {
        &self.header.title
    }
}

fn main() {
    mut d = D { header: H { title: 3, sub: 4 }, body: B { n: 0 } }
    t = d.title()
    d.body.n := 1
    print(*t)
}
