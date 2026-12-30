// An exclusive result that may point at either field protects both.
struct H { title: u32 }
struct B { n: u32 }
struct D { header: H, body: B }

fn pick_mut(d: &mut D, c: bool) -> &mut u32 {
    if c { &mut d.header.title } else { &mut d.body.n }
}

fn main() {
    mut d = D { header: H { title: 3 }, body: B { n: 0 } }
    r = pick_mut(&mut d, true)
    print(d.body.n)
    *r := 7
}
