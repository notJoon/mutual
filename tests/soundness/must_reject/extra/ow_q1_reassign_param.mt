fn take(b: Box<u32>) -> u32 { *b }
fn steal(mut p: &mut Box<u32>, q: &mut Box<u32>) -> u32 {
    b = *p
    p := q
    take(b)
}
fn main() -> u32 {
    mut x = box(7)
    mut y = box(8)
    a = steal(&mut x, &mut y)
    a + take(x)
}
