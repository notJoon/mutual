-- pair: EOL_bad
-- expect: reject
-- why: The linear token in the enum payload is matched with a wildcard and silently dropped.
linear type Tok(v: u32)
linear type Msg = Has(Tok) | Empty
fn open(m: Msg, res: &out u32) {
    match m {
        Has(_) -> {
            *res := 0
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
