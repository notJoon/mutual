-- pair: GL
-- expect: 42
linear struct Tok { v: u32 }
fn eat(t: Tok) -> u32 {
    Tok(v: v) = t
    v
}
fn consume<t: ?Discard>(x: t, f: fn (t -> u32)) -> u32 {
    f(x)
}
fn main() -> u32 {
    t = Tok(v: 42)
    consume(t, eat)
}
