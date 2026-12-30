// A public function in a cycle is judged by its signature, so the result borrows the whole argument.
struct H { title: u32, sub: u32 }
struct B { n: u32 }
struct D { header: H, body: B }

fn f(d: &D, k: u8) -> &u32 {
    if k == 0 { &d.header.title } else { g(d, k - 1) }
}

pub fn g(d: &D, k: u8) -> &u32 {
    f(d, k)
}

fn main() {
    mut d = D { header: H { title: 3, sub: 4 }, body: B { n: 0 } }
    t = f(&d, 1)
    d.body.n := 1
    print(*t)
}
