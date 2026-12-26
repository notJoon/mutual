struct S {
    value: u32,
    previous: u32,
}
fn init(p: &mut u32, v: u32) {
    *p = v
}
fn replace(s: &mut S, v: u32) {
    init(&mut s.previous, s.value);
    init(&mut s.value, v);
}
fn run() -> u32 {
    let mut s = S {
        value: 2,
        previous: 0,
    };
    replace(&mut s, 40);
    s.value + s.previous
}

fn main() {
    println!("{}", run());
}
