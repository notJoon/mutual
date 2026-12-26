struct C {
    i: u32,
    sum: u32,
}
fn run() -> u32 {
    let mut c = C { i: 0, sum: 0 };
    loop {
        if c.i == 7 {
            break;
        }
        c.sum += 6;
        c.i += 1;
    }
    c.sum
}

fn main() {
    println!("{}", run());
}
