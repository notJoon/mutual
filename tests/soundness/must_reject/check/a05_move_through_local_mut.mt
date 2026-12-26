fn take(b: Box<u32>) -> u32 { *b }
fn main() -> u32 {
    mut x = box(7)
    r = &mut x
    y = *r
    take(y) + take(x)
}
