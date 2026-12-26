fn take(b: Box<u32>) -> u32 { *b }
fn steal(p: &mut Box<u32>) -> u32 {
    q = p
    b = *q
    take(b)
}
fn main() -> u32 {
    mut x = box(7)
    a = steal(&mut x)
    a + take(x)
}
