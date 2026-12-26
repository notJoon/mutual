-- pair: OU
-- expect: 42
fn init(p: &out (u32, u32), x: u32) {
    *p := (x, x + 2)
}
fn main() -> u32 {
    mut t: (u32, u32);
    init(&out t, 20)
    (a, b) = t
    a + b
}
