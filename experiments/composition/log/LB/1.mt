-- pair: LB
-- expect: 42
linear struct Tok { v: u32 }
fn eat(t: Tok) -> u32 {
    Tok(v: v) = t
    v
}
fn main() -> u32 {
    b = box(Tok(v: 42))
    t = unbox(b)
    eat(t)
}
