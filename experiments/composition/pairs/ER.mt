-- pair: ER
-- expect: 42
enum Op { Add(u32), Stop }
fn go(op: Op, acc: u32) -> u32 {
    match op {
        Stop -> acc
        Add(n) -> {
            next = if n == 1 { Stop } else { Add(n - 1) }
            become go(next, acc + n)
        }
    }
}
fn main() -> u32 {
    go(Add(8), 6)
}
