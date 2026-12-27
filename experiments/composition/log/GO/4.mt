-- pair: GO
-- expect: 42
struct P { a: u32, b: u32 }
fn put<t>(dst: &out t, v: t) {
    *dst := v
}
fn main() -> u32 {
    mut n: u32 = 0
    mut p = P(a: 0, b: 0)
    put(&out n, 2)
    put(&out p, P(a: 30, b: 10))
    n + p.a + p.b
}
