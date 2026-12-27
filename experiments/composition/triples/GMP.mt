-- pair: GMP
-- expect: 23
struct Pair<t> { a: t, b: t }
fn swap<t: Copy>(x: &mut t, y: &mut t) {
    tmp = *x
    *x := *y
    *y := tmp
}
fn bump(x: &mut u32) {
    *x := *x + 1
}
fn main() -> u32 {
    mut p = Pair(a: 2, b: 20)
    ra = &mut p.a
    bump(&mut p.b)
    swap(&mut ra, &mut p.b)
    bump(&mut ra)
    p.a + p.b - 1 + 0
}
