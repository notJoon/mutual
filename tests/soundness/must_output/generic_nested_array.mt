struct W<t> { tag: u8, xs: [t; 2], after: u8 }
fn get(w: &W<u8>) -> u64 = widen(w.xs[0]) + widen(w.xs[1]) * 1000 + widen(w.after) * 1000000
fn main() -> u64 {
    xs: [u8; 2] = [100, 200]
    w: W<u8> = W(tag: 7, xs: xs, after: 5)
    get(&w)
}
