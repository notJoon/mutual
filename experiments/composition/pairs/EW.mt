-- pair: EW
-- expect: 42
enum Step { Add(u32), Stop }
fn next(i: u32) -> Step {
    if i < 7 {
        Add(6)
    } else {
        Stop
    }
}
fn main() -> u32 {
    mut i: u32 = 0
    mut s: u32 = 0
    loop {
        match next(i) {
            Add(n) -> { s := s + n }
            Stop -> break
        }
        i := i + 1
    }
    s
}
