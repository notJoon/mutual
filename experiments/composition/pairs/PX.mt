-- pair: PX
-- expect: 42
pub struct P { pub a: u32, pub b: u32 }
pub fn a_mut(p: &mut P) -> &mut u32 from p.a = &mut p.a
fn main() -> u32 {
    mut p = P(a: 20, b: 20)
    ra = a_mut(&mut p)
    rb = &mut p.b
    *rb := *rb + 1
    *ra := *ra + 1
    p.a + p.b
}
