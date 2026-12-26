-- pair: GM
-- expect: 42
fn put<t>(p: &mut t, v: t) {
    *p := v
}
fn main() -> u32 {
    mut x: u32 = 0
    mut b = false
    put(&mut x, 42)
    put(&mut b, true)
    if b {
        x
    } else {
        0
    }
}
