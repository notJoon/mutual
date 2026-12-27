-- pair: MP
-- expect: 42
struct P { a: u32, b: u32 }
fn transfer(from_: &mut u32, to: &mut u32, n: u32) {
    *from_ := *from_ - n
    *to := *to + n * 2
}
fn main() -> u32 {
    mut p = P(a: 10, b: 22)
    transfer(&mut p.a, &mut p.b, 10)
    p.a + p.b
}
