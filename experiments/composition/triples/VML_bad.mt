-- pair: VML_bad
-- expect: reject
-- why: The linear value is consumed while the view of it is still passed to the accumulator.
linear struct Tok { v: u32 }
fn peek(t: &Tok) -> &u32 from t = &t.v
fn add(acc: &mut u32, x: &u32) {
    *acc := *acc + *x
}
fn eat(t: Tok) -> u32 {
    Tok(v: v) = t
    v
}
fn main() -> u32 {
    mut sum: u32 = 0
    t = Tok(v: 21)
    r = peek(&t)
    n = eat(t)
    add(&mut sum, r)
    sum + n
}
