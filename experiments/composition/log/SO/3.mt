-- pair: SO
-- expect: 42
struct P { x: u32, y: u32 }
fn init(p: &out P, k: u32) {
    *p := P(x: k, y: k + 2)
}
fn main() -> u32 {
    mut p = P(x: 0, y: 0)
    init(&out p, 20)
    p.x + p.y
}
