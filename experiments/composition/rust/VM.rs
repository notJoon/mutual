struct P {
    a: u32,
    b: u32,
}
fn bump_view(p: &mut P) -> &u32 {
    p.a += 1;
    &p.a
}
fn run() -> u32 {
    let mut p = P { a: 20, b: 0 };
    let v = bump_view(&mut p);
    let x = *v;
    let w = bump_view(&mut p);
    x + *w - 1
}

fn main() {
    println!("{}", run());
}
