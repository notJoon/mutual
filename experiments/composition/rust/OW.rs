fn init(dst: &mut u32, i: u32) {
    *dst = i * 2
}
fn run() -> u32 {
    let mut i: u32 = 0;
    let mut s: u32 = 0;
    while i < 7 {
        let mut x: u32 = 0;
        init(&mut x, i);
        s += x;
        i += 1;
    }
    s
}

fn main() {
    println!("{}", run());
}
