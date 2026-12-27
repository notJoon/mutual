-- pair: VP
-- expect: 42
struct P { a: u32, b: u32 }
fn get_a(p: &u32) -> &u32 from p {
    p
}
fn bump(x: &mut u32) {
    *x := *x + 1
}
fn main() -> u32 {
    mut p = P(a: 20, b: 20)
    ra = get_a(&p.a)
    bump(&mut p.b)
    bump(&mut p.b)
    *ra + p.b
}
