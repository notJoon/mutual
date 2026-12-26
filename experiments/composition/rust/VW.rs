fn max<'a>(a: &'a u32, b: &'a u32) -> &'a u32 {
    if *a > *b {
        a
    } else {
        b
    }
}
fn run() -> u32 {
    let x: u32 = 10;
    let y: u32 = 42;
    let z: u32 = 30;
    let mut best = &x;
    let mut i: u32 = 0;
    while i < 2 {
        if i == 0 {
            best = max(best, &y);
        } else {
            best = max(best, &z);
        }
        i += 1;
    }
    *best
}

fn main() {
    println!("{}", run());
}
