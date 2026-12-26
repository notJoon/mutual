enum Opt {
    Some(u32),
    None,
}
fn init(p: &mut Opt, n: u32) {
    if n > 0 {
        *p = Opt::Some(n)
    } else {
        *p = Opt::None
    }
}
fn run() -> u32 {
    let mut o = Opt::None;
    init(&mut o, 42);
    match o {
        Opt::Some(x) => x,
        Opt::None => 0,
    }
}

fn main() {
    println!("{}", run());
}
