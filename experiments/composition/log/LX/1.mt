-- pair: LX
-- expect: 42
pub linear struct Tok { pub n: u32, pub m: u32 }
pub fn peek(t: &Tok) -> &u32 from t.n {
    &t.n
}
fn close(t: Tok) -> u32 {
    Tok(n: a, m: b) = t
    a + b
}
fn main() -> u32 {
    t = Tok(n: 20, m: 2)
    r = peek(&t)
    seen = *r
    seen + close(t)
}
