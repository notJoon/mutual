-- pair: LW
-- expect: 42
linear struct Tok { n: u32 }
fn step(t: Tok) -> Tok {
    Tok(n: v) = t
    Tok(n: v + 6)
}
fn finish(t: Tok) -> u32 {
    Tok(n: v) = t
    v
}
fn main() -> u32 {
    mut t = Tok(n: 0)
    mut i: u32 = 0
    while i < 7 {
        t := step(t)
        i := i + 1
    }
    finish(t)
}
