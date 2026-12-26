fn swap<A, B>(t: (A, B)) -> (B, A) {
    let (x, y) = t;
    (y, x)
}
fn run() -> u32 {
    let (p, q) = swap((2, true));
    let (r, s) = swap((q, 40));
    if p {
        r + s
    } else {
        0
    }
}

fn main() {
    println!("{}", run());
}
