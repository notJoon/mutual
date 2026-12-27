struct W<t> { tag: u8, p: (t, t), after: u8 }
fn get(w: &W<u16>) -> u64 { (a, b) = w.p; widen(a) + widen(b) * 1000 + widen(w.after) * 1000000 }
fn main() -> u64 {
    pr: (u16, u16) = (300, 400)
    w: W<u16> = W(tag: 1, p: pr, after: 9)
    get(&w)
}
