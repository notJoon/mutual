-- pair: MB
-- expect: 42
fn bump(p: &mut u32) {
    *p := *p + 1
}
fn main() -> u32 {
    mut b = box(40)
    bump(&mut *b)
    r = &mut *b
    bump(&mut r)
    *b
}
