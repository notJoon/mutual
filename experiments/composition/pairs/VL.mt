-- pair: VL
-- expect: 42
linear struct Tok { v: u32 }
fn peek(t: &Tok) -> &u32 from t = &t.v
fn eat(t: Tok) -> u32 {
    Tok(v: v) = t
    v
}
fn main() -> u32 {
    t = Tok(v: 21)
    r = peek(&t)
    x = *r
    x + eat(t)
}
