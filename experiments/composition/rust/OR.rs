fn fill(p: &mut u32, n: u32, acc: u32) {
    *p = acc;
    if n > 0 {
        fill(&mut *p, n - 1, acc + 7)
    }
}
fn run() -> u32 {
    let mut x: u32 = 0;
    fill(&mut x, 6, 0);
    x
}

fn main() {
    println!("{}", run());
}
