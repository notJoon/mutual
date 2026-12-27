struct P { a: u32, b: u32 }
fn two(p: &P) -> (&u32, &u32) = (&p.a, &p.b)
fn main() -> u32 {
    mut x = P(a: 1, b: 2)
    (r0, r1) = two(&x)
    x.a := 7
    *r1
}
