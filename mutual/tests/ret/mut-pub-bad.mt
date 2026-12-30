// A public function returning an exclusive view borrows the whole argument.
struct H { title: u32 }
struct B { n: u32 }
struct D { header: H, body: B }

pub fn title_mut(d: &mut D) -> &mut u32 {
    &mut d.header.title
}

fn main() {
    mut d = D { header: H { title: 3 }, body: B { n: 0 } }
    r = title_mut(&mut d)
    d.body.n := 1
    *r := 7
}
