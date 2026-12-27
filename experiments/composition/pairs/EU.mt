-- pair: EU
-- expect: 42
enum Opt { Some(u32), None }
fn split(a: Opt) -> (u32, bool) {
    match a {
        Some(x) -> (x, true)
        None -> (0, false)
    }
}
fn main() -> u32 {
    (s, ok) = split(Some(42))
    (t, no) = split(None)
    if ok and not no {
        s + t
    } else {
        0
    }
}
