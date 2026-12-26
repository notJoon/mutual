struct P {
    v: u32,
    w: u32,
}
fn choose<'a, T>(a: &'a T, b: &'a T, first: bool) -> &'a T {
    if first {
        a
    } else {
        b
    }
}
fn run() -> u32 {
    let x = P { v: 40, w: 0 };
    let y = P { v: 0, w: 2 };
    let l = choose(&x, &y, true);
    let r = choose(&x, &y, false);
    l.v + r.w
}

fn main() {
    println!("{}", run());
}
