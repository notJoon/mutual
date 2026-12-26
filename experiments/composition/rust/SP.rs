struct Inner {
    a: u32,
    b: u32,
}
struct Outer {
    left: Inner,
    right: Inner,
}
fn add(dst: &mut u32, src: &u32) {
    *dst += *src
}
fn run() -> u32 {
    let mut o = Outer {
        left: Inner { a: 1, b: 20 },
        right: Inner { a: 19, b: 2 },
    };
    let la = &mut o.left.a;
    add(&mut o.right.a, &o.left.b);
    add(&mut *la, &o.right.b);
    *la += 0;
    o.left.a + o.right.a
}

fn main() {
    println!("{}", run());
}
