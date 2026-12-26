type H(b: Box<u32>)
fn take(b: Box<u32>) -> u32 { *b }
fn steal(p: &H) -> u32 {
    H(b: bx) = *p
    take(bx)
}
fn main() -> u32 {
    h = H(b: box(7))
    a = steal(&h)
    H(b: b2) = h
    a + take(b2)
}
