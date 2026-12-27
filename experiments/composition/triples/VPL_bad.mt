-- pair: VPL_bad
-- expect: reject
-- why: The view into the struct's linear field is read after the struct was destructured and the value consumed.
linear struct Tok { v: u32 }
linear struct S { tok: Tok, hits: u32 }
fn peek(t: &Tok) -> &u32 from t = &t.v
fn eat(t: Tok) -> u32 {
    Tok(v: v) = t
    v
}
fn main() -> u32 {
    mut s = S(tok: Tok(v: 40), hits: 0)
    r = peek(&s.tok)
    hits = &mut s.hits
    *hits := *hits + 2
    a: u32 = *r
    S(tok: t, hits: h) = s
    x = eat(t)
    x + h + a + *r
}
