fn bump(p: &mut u32) {
    *p += 1
}
fn run() -> u32 {
    let mut b = Box::new(40);
    bump(&mut b);
    let r = &mut *b;
    bump(r);
    *b
}

fn main() {
    println!("{}", run());
}
