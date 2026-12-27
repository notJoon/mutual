linear struct Tok { v: u32 }
fn consume(t: Tok) -> u32 { Tok(v: v) = t; v }
fn peek(t: &Tok) -> u32 = t.v
fn main() -> u32 {
    t1 = Tok(v: 1)
    t2 = Tok(v: 2)
    c = move () -> consume(t1) + peek(&t2)
    c()
}
