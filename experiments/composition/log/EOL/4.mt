-- pair: EOL
-- expect: 42
linear struct Tok { v: u32 }
linear enum Msg { Has(Tok), Empty }
fn open(m: Msg, res: &out u32) {
    match m {
        Has(t) -> {
            Tok(v: v) = t
            *res := v
        }
        Empty -> { *res := 0 }
    }
}
fn main() -> u32 {
    mut a: u32 = 0
    mut b: u32 = 0
    open(Has(Tok(v: 42)), &out a)
    open(Empty, &out b)
    a + b
}
