-- pair: TL
-- expect: 42
linear struct Tok { v: u32 }
trait Close { fn close(self) -> u32 }
instance Close for Tok {
    fn close(self) -> u32 {
        Tok(v: v) = self
        v
    }
}
fn main() -> u32 {
    a = Tok(v: 40)
    b = Tok(v: 2)
    a.close() + b.close()
}
