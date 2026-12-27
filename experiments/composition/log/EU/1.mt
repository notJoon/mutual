-- pair: EU
-- expect: 42
enum Opt { Some(u32), None }
fn combine(a: Opt, b: Opt) -> (u32, bool) {
    match (a, b) {
        (Some(x), Some(y)) -> (x + y, true)
        (Some(x), None) -> (x, false)
        (None, Some(y)) -> (y, false)
        (None, None) -> (0, false)
    }
}
fn main() -> u32 {
    (s, ok) = combine(Some(30), Some(11))
    (t, no) = combine(None, Some(1))
    if ok and not no {
        s + t
    } else {
        0
    }
}
