view struct H { r: &mut u32 }
fn w(r: &mut u32) { *r := 5 }
fn f(h: H) -> u32 {
    q = &*h.r
    w(&mut h.r)
    *q
}
fn main() -> u32 {
    mut x: u32 = 1
    f(H(r: &mut x))
}
