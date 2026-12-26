enum Opt {
    Some(u32),
    None,
}
fn split(a: Opt) -> (u32, bool) {
    match a {
        Opt::Some(x) => (x, true),
        Opt::None => (0, false),
    }
}
fn run() -> u32 {
    let (s, ok) = split(Opt::Some(42));
    let (t, no) = split(Opt::None);
    if ok && !no {
        s + t
    } else {
        0
    }
}

fn main() {
    println!("{}", run());
}
