-- expect: 17 ((3 + 4) * 2 + 3)
-- a read-only capture of a non-Copy value is held by shared view: `p` stays usable afterwards
struct P { a: u32, b: u32 }
fn total(p: &P) -> u32 = p.a + p.b
fn main() -> u32 {
    p = P(a: 3, b: 4)
    f = () -> total(&p)
    x = f() + f()
    x + p.a
}
