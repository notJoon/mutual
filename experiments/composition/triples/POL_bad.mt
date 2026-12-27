-- pair: POL_bad
-- expect: reject
-- why: The callee reads its &out parameter before filling it.
linear struct Tok { v: u32 }
struct S { res: u32, seen: u32 }
fn take(t: Tok, p: &out u32) {
    Tok(v: v) = t
    *p := *p + v
}
fn main() -> u32 {
    mut s = S(res: 0, seen: 2)
    seen = &mut s.seen
    take(Tok(v: 40), &out s.res)
    *seen := *seen + s.res
    s.seen
}
