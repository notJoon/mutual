enum Opt {
    Some(u32),
    None,
}
struct H {
    o: Opt,
    n: u32,
}
fn slot(o: &Opt) -> &Opt {
    o
}
fn run() -> u32 {
    let mut h = H {
        o: Opt::Some(40),
        n: 0,
    };
    let r = slot(&h.o);
    h.n = 2;
    match *r {
        Opt::Some(x) => x + h.n,
        Opt::None => 0,
    }
}

fn main() {
    println!("{}", run());
}
