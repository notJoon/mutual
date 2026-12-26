fn put<T>(p: &mut T, v: T) {
    *p = v
}
fn run() -> u32 {
    let mut x: u32 = 0;
    let mut b = false;
    put(&mut x, 42);
    put(&mut b, true);
    if b {
        x
    } else {
        0
    }
}

fn main() {
    println!("{}", run());
}
