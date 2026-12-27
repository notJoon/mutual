linear struct Tok { v: u32 }
fn main() -> u32 {
    t = Tok(v: 1)
    c = () -> { Tok(v: v) = t; v }
    r: &dyn (once () -> u32) = &c
    0
}
