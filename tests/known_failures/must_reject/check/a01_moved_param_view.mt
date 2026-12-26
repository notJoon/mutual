fn f(p: &mut u32) -> u32 {
    r = p
    q = &*r
    *r := 5
    *q
}
fn main() -> u32 {
    mut x: u32 = 1
    f(&mut x)
}
