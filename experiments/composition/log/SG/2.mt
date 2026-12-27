-- pair: SG
-- expect: 42
struct Pair<t> { x: t, y: t }
fn swap<t>(p: Pair<t>) -> Pair<t> {
    Pair(x: a, y: b) = p
    Pair(x: b, y: a)
}
fn main() -> u32 {
    p = swap(Pair(x: 2, y: 4))
    q = swap(Pair(x: 10, y: 0))
    p.x * 10 + p.y + q.y - q.x - 10
}
