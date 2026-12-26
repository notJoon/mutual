fn take(b: Box<u32>) -> u32 { *b }
fn steal(p: &Box<u32>) -> u32 {
    y = *p
    take(y)
}
fn main() -> u32 {
    x = box(7)
    a = steal(&x)
    a + take(x)
}
