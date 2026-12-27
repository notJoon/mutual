-- pair: MLR
-- expect: 42
linear struct Tok { step: u32 }
fn finish(t: Tok) -> u32 {
    Tok(step: s) = t
    s
}
fn go(t: Tok, n: u32, acc: &mut u32) -> u32 {
    if n == 0 {
        finish(t)
    } else {
        Tok(step: s) = t
        *acc := *acc + s
        become go(Tok(step: s), n - 1, &mut *acc)
    }
}
fn main() -> u32 {
    mut sum: u32 = 0
    last = go(Tok(step: 6), 6, &mut sum)
    sum + last
}
