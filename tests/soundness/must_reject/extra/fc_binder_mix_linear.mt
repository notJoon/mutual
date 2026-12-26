linear type Tok()
linear type P = P(Tok, Tok)
fn consume(t: Tok) { Tok() = t }
fn main() -> u32 {
    p = P(Tok(), Tok())
    match p { P(&a, b) -> consume(b) }
    0
}
