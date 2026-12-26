enum Op {
    Add(u32),
    Stop,
}
fn go(op: Op, acc: u32) -> u32 {
    match op {
        Op::Stop => acc,
        Op::Add(n) => {
            let next = if n == 1 { Op::Stop } else { Op::Add(n - 1) };
            go(next, acc + n)
        }
    }
}
fn run() -> u32 {
    go(Op::Add(8), 6)
}

fn main() {
    println!("{}", run());
}
