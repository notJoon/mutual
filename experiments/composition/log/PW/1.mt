-- pair: PW
-- expect: 42
struct P { a: u32, b: u32 }
fn main() -> u32 {
    mut p = P(a: 0, b: 0)
    ra = &mut p.a
    while p.b < 7 {
        *ra := *ra + 5
        p.b := p.b + 1
    }
    p.a + p.b
}
