fn make(x: u32) -> (Box<u32>, Box<u32>) {
    (Box::new(x), Box::new(x + 2))
}
fn run() -> u32 {
    let (mut a, b) = make(20);
    *a += 0;
    let pair = (b, a);
    let (c, d) = pair;
    *c + *d
}

fn main() {
    println!("{}", run());
}
