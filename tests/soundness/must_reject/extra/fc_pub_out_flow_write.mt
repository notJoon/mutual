pub fn pick(a: &u32, dst: &out &u32) {
    *dst := a
}
fn main() -> u32 {
    mut x: u32 = 42
    y: u32 = 7
    mut r = &y
    pick(&x, &out r)
    x := 1
    *r
}
