-- pair: VO
-- expect: 42
fn pick(a: &u32, b: &u32, dst: &out &u32) {
    if *a > *b {
        *dst := a
    } else {
        *dst := b
    }
}
fn main() -> u32 {
    x: u32 = 42
    y: u32 = 7
    mut r: &u32;
    pick(&x, &y, &out r)
    *r
}
