-- pair: ML
-- expect: 42
linear struct Tok { v: u32 }
fn bump(t: &mut Tok) {
    t.v := t.v + 1
}
fn eat(t: Tok) -> u32 {
    Tok(v: v) = t
    v
}
fn main() -> u32 {
    mut t = Tok(v: 40)
    bump(&mut t)
    bump(&mut t)
    eat(t)
}
