fn alternate<T: Copy>(a: T, b: T, n: u32) -> T {
    let mut x = a;
    let mut y = b;
    let mut i: u32 = 0;
    while i < n {
        let tmp = x;
        x = y;
        y = tmp;
        i += 1;
    }
    x
}
fn run() -> u32 {
    alternate(2, 40, 3) + alternate(2, 40, 4)
}

fn main() {
    println!("{}", run());
}
