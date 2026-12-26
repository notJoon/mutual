fn run() -> u32 {
    let mut b = Box::new(0);
    let mut i: u32 = 0;
    while i < 7 {
        b = Box::new(*b + 6);
        i += 1;
    }
    *b
}

fn main() {
    println!("{}", run());
}
