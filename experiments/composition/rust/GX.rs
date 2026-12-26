struct Pair<T> {
    a: T,
    b: T,
}
fn first<T>(a: &T) -> &T {
    a
}
fn run() -> u32 {
    let mut p = Pair { a: 40, b: 1 };
    let r = first(&p.a);
    p.b = 2;
    *r + p.b
}

fn main() {
    println!("{}", run());
}
