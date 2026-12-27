-- pair: GV
-- expect: 42
struct P { v: u32, w: u32 }
fn choose<t>(a: &t, b: &t, first: bool) -> &t from a, b {
    if first {
        a
    } else {
        b
    }
}
fn main() -> u32 {
    x = P(v: 40, w: 0)
    y = P(v: 0, w: 2)
    l = choose(&x, &y, true)
    r = choose(&x, &y, false)
    l.v + r.w
}
