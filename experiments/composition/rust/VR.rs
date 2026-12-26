fn last<'a>(a: &'a u32, b: &'a u32, n: u32) -> &'a u32 {
    if n == 0 {
        a
    } else {
        last(b, a, n - 1)
    }
}
fn run() -> u32 {
    let x: u32 = 2;
    let y: u32 = 40;
    let p = *last(&x, &y, 3);
    let q = *last(&x, &y, 4);
    p + q
}

fn main() {
    println!("{}", run());
}
