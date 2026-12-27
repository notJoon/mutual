type P(a: u32, b: u32)
fn two(p: &P) -> (&u32, &u32) = (&p.a, &p.a)
fn main() -> u32 {
    mut x = P(a: 1, b: 2)
    (r0, r1) = two(&x)
    x := P(a: 7, b: 8)
    *r0
}
