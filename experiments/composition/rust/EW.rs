enum Step {
    Add(u32),
    Stop,
}
fn next(i: u32) -> Step {
    if i < 7 {
        Step::Add(6)
    } else {
        Step::Stop
    }
}
fn run() -> u32 {
    let mut i: u32 = 0;
    let mut s: u32 = 0;
    loop {
        match next(i) {
            Step::Add(n) => s += n,
            Step::Stop => break,
        }
        i += 1;
    }
    s
}

fn main() {
    println!("{}", run());
}
