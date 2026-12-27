-- pair: SU
-- expect: 42
struct P { x: u32, y: u32 }
fn split(p: P) -> (u32, P) {
    s = p.x + p.y
    (s, P(x: p.y, y: p.x))
}
fn main() -> u32 {
    p = P(x: 10, y: 11)
    (s, q) = split(p)
    (t, r) = split(q)
    s + t + r.x - r.y + 1
}
