-- pair: LBX
-- expect: 42
pub linear struct Tok { pub cell: Box<u32> }
pub fn peek(t: &Tok) -> &u32 from t.cell = &*t.cell
fn mk(v: u32) -> Tok = Tok(cell: box(v))
fn eat(t: Tok) -> u32 {
    Tok(cell: c) = t
    *c
}
fn main() -> u32 {
    t = mk(21)
    r = peek(&t)
    a: u32 = *r
    a + eat(t)
}
