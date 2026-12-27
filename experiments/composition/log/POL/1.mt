-- pair: POL
-- expect: 42
linear struct Tok { v: u32 }
struct S { out: u32, seen: u32 }
fn take(t: Tok, p: &out u32) {
    Tok(v: v) = t
    *p := v
}
fn main() -> u32 {
    mut s = S(out: 0, seen: 2)
    seen = &mut s.seen
    take(Tok(v: 40), &out s.out)
    *seen := *seen + s.out
    s.seen
}
