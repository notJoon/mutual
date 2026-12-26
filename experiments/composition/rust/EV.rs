enum Opt {
    Some(u32),
    None,
}
fn get<'a>(o: &Opt, a: &'a u32, b: &'a u32) -> &'a u32 {
    match *o {
        Opt::Some(n) => {
            if n > 0 {
                a
            } else {
                b
            }
        }
        Opt::None => b,
    }
}
fn run() -> u32 {
    let p = Opt::Some(1);
    let q = Opt::None;
    let a: u32 = 40;
    let b: u32 = 2;
    let x = get(&p, &a, &b);
    let y = get(&q, &a, &b);
    *x + *y
}

fn main() {
    println!("{}", run());
}
