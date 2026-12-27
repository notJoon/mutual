-- pair: SV
-- expect: 42
struct P { x: u32, y: u32 }
fn bigger(p: &P) -> &u32 from p {
    if p.x > p.y {
        &p.x
    } else {
        &p.y
    }
}
fn main() -> u32 {
    p = P(x: 2, y: 42)
    r = bigger(&p)
    *r
}
