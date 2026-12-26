fn step(x: &mut u32, i: &mut u32) {
    *i += 1;
    *x += *i;
}
fn run() -> u32 {
    let mut x: u32 = 14;
    let mut i: u32 = 0;
    while i < 100 {
        step(&mut x, &mut i);
        if i < 7 {
            continue;
        }
        break;
    }
    x
}

fn main() {
    println!("{}", run());
}
