fn pick<'a>(a: &'a u32, b: &'a u32, dst: &mut &'a u32) {
    if *a > *b {
        *dst = a
    } else {
        *dst = b
    }
}
fn run() -> u32 {
    let x: u32 = 42;
    let y: u32 = 7;
    let mut r = &y;
    pick(&x, &y, &mut r);
    *r
}

fn main() {
    println!("{}", run());
}
