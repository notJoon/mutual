fn f(mut p: &mut Box<u32>, q: &mut Box<u32>) -> u32 {
    b = *p
    p := q
    *p := box(9)
    unbox(b)
}
fn main() -> u32 {
    mut x = box(1)
    mut y = box(2)
    r = f(&mut x, &mut y)
    r + unbox(x)
}
