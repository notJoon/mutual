struct P { a: u32, b: u32 }
fn two(p: &P) -> (&u32, &u32) = (&p.a, &p.a)
fn esc() -> &u32 {
    x = P(a: 1, b: 2)
    (r0, r1) = two(&x)
    r1
}
fn main() -> u32 { 0 }
