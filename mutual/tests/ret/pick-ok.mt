// A result that may point at either field leaves the others writable.
struct H { title: u32 }
struct B { n: u32 }
struct D { header: H, body: B, extra: u32 }

fn pick(d: &D, c: bool) -> &u32 {
    if c { &d.header.title } else { &d.body.n }
}

fn main() {
    mut d = D { header: H { title: 3 }, body: B { n: 0 }, extra: 0 }
    t = pick(&d, true)
    d.extra := 1
    print(*t)
}
