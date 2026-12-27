-- pair: LR
-- expect: 42
linear struct Tok { v: u32 }
fn run(t: Tok, n: u32) -> u32 {
    Tok(v: v) = t
    if n == 0 {
        v
    } else {
        become run(Tok(v: v + 6), n - 1)
    }
}
fn main() -> u32 {
    run(Tok(v: 0), 7)
}
