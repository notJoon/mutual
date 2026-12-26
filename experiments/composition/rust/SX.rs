struct Inner {
    v: u32,
    w: u32,
}
struct Outer {
    inner: Inner,
    n: u32,
}
fn value(v: &u32) -> &u32 {
    v
}
fn run() -> u32 {
    let mut o = Outer {
        inner: Inner { v: 40, w: 0 },
        n: 1,
    };
    let r = value(&o.inner.v);
    o.n = 2;
    *r + o.n
}

fn main() {
    println!("{}", run());
}
