fn peek(o: &out Box<u32>) -> u32 {
    r = &*o
    v = **r
    *o := box(1)
    v
}
fn main() -> u32 { mut x: Box<u32>; peek(&out x) }
