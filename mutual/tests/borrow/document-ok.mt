// A title view leaves the body writable.
struct H { title: u32 }
struct B { n: u32 }
struct D { header: H, body: B }

fn main() {
    mut d = D { header: H { title: 3 }, body: B { n: 0 } }
    t = &d.header.title
    d.body.n := 1
    print(*t)
}
