view struct W { r: &u32 }
fn store(dst: &mut &u32, src: &u32) { *dst := src }
fn main() -> u32 {
    a: u32 = 1
    mut w = W(r: &a)
    if true {
        b: u32 = 2
        store(&mut w.r, &b)
    }
    *w.r
}
