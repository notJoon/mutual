fn next(a: u32, b: u32) -> (u32, u32) {
    (b, a + b)
}
fn run() -> u32 {
    let mut a: u32 = 0;
    let mut b: u32 = 1;
    let mut i: u32 = 0;
    loop {
        if i == 8 {
            break;
        }
        let (x, y) = next(a, b);
        a = x;
        b = y;
        i += 1;
    }
    a + b * 1 - 13
}

fn main() {
    println!("{}", run());
}
