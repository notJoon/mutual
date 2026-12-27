-- pair: VX
-- expect: 42
pub struct H { pub a: u32, pub b: u32, pub c: u32 }
pub fn pick(x: &H, y: &H) -> &u32 from x.a, y.b {
    if x.a > y.b {
        &x.a
    } else {
        &y.b
    }
}
fn main() -> u32 {
    mut x = H(a: 40, b: 0, c: 0)
    mut y = H(a: 0, b: 1, c: 0)
    r = pick(&x, &y)
    x.c := 1
    y.a := 1
    *r + x.c + y.a
}
