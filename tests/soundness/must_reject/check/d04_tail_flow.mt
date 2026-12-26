fn store(dst: &mut &u32, s: &u32) { *dst := s }
fn f(dst: &mut &u32, s: &u32) { become store(&mut dst, s) }
fn main() -> u32 {
    a: u32 = 1
    mut r: &u32 = &a
    if true {
        b: u32 = 2
        f(&mut r, &b)
    }
    *r
}
