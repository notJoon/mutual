linear struct Tok { v: u32 }
fn mk() -> Tok = Tok(v: 42)
fn eat(t: Tok) -> u32 { Tok(v: v) = t; v }
fn main() -> u32 = eat(mk())
