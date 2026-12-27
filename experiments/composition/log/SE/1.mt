-- pair: SE
-- expect: 42
struct P { x: u32, y: u32 }
enum Shape { Pt(p: P), Empty }
fn sum(s: Shape) -> u32 = match s {
    Pt(P(x: a, y: b)) -> a + b
    Empty -> 0
}
fn main() -> u32 {
    s = Pt(P(x: 40, y: 2))
    sum(s) + sum(Empty)
}
