-- pair: TL
-- expect: 42
linear struct Tok { v: u32 }
trait Close<t> { fn close(x: t) -> u32 }
instance Close<Tok> {
    fn close(x: Tok) -> u32 {
        Tok(v: v) = x
        v
    }
}
fn main() -> u32 {
    a = Tok(v: 40)
    b = Tok(v: 2)
    a.close() + b.close()
}
