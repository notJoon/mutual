-- pair: EM
-- expect: 42
enum State { Idle(u32), Busy(u32) }
fn step(s: &mut State) {
    match *s {
        Idle(n) -> { *s := Busy(n + 1) }
        Busy(n) -> { *s := Idle(n * 2) }
    }
}
fn value(s: State) -> u32 = match *s {
    Idle(n) -> n
    Busy(n) -> n
}
fn main() -> u32 {
    mut s = Idle(20)
    step(&mut s)
    step(&mut s)
    value(s)
}
