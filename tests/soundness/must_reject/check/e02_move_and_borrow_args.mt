fn take(b: Box<u32>) -> u32 { *b }
fn g(b: Box<u32>, r: &Box<u32>) -> u32 {
    x = take(b)
    y = take(*r)
    x + y
}
fn main() -> u32 {
    b = box(3)
    g(b, &b)
}
