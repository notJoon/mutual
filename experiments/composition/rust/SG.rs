struct Pair<T> {
    x: T,
    y: T,
}
fn swap<T>(p: Pair<T>) -> Pair<T> {
    let Pair { x: a, y: b } = p;
    Pair { x: b, y: a }
}
fn run() -> u32 {
    let p = swap(Pair { x: 2, y: 4 });
    let q = swap(Pair { x: 10, y: 0 });
    p.x * 10 + p.y + q.y - q.x - 10
}

fn main() {
    println!("{}", run());
}
