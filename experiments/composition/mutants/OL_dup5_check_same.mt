-- pair: OL
-- expect: 42
linear struct Tok { v: u32 }
fn make(t: &out Tok, v: u32) {
    *t := Tok(v: v)
    *t := Tok(v: v)
}
fn eat(t: Tok) -> u32 {
    Tok(v: v) = t
    v
}
fn main() -> u32 {
    mut t = Tok(v: 40)
    a = eat(t)
    make(&out t, 2)
    a + eat(t)
}
