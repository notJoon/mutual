-- pair: PR
-- expect: 42
struct P { a: u32, b: u32 }
fn go(p: &mut P, n: u32) {
    if n > 0 {
        ra = &mut p.a
        p.b := p.b + 2
        *ra := *ra + p.b
        become go(&mut p, n - 1)
    }
}
fn main() -> u32 {
    mut p = P(a: 18, b: 0)
    go(&mut p, 4)
    p.a + p.b - 4
}
