fn set<T: Copy>(b: &mut Box<T>, v: T) {
    **b = v
}
fn take<T: Copy>(b: Box<T>) -> T {
    *b
}
fn run() -> u32 {
    let mut b = Box::new(1);
    set(&mut b, 40);
    let c = Box::new(2);
    take(b) + take(c)
}

fn main() {
    println!("{}", run());
}
