-- pair: LU
-- expect: 42
linear struct Tok { v: u32 }
fn split(t: Tok) -> (Tok, Tok) {
    Tok(v: v) = t
    (Tok(v: v / 2), Tok(v: v - v / 2))
}
fn eat(t: Tok) -> u32 {
    Tok(v: v) = t
    v
}
fn main() -> u32 {
    (a, b) = split(Tok(v: 42))
    eat(a) + eat(b)
}
