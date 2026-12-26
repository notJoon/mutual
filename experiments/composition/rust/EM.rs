enum State {
    Idle(u32),
    Busy(u32),
}
fn step(s: &mut State) {
    match *s {
        State::Idle(n) => *s = State::Busy(n + 1),
        State::Busy(n) => *s = State::Idle(n * 2),
    }
}
fn value(s: State) -> u32 {
    match s {
        State::Idle(n) => n,
        State::Busy(n) => n,
    }
}
fn run() -> u32 {
    let mut s = State::Idle(20);
    step(&mut s);
    step(&mut s);
    value(s)
}

fn main() {
    println!("{}", run());
}
