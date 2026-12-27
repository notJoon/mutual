view struct W { r: &u32 }
fn main() -> u32 {
    a: u32 = 1
    mut w = W(r: &a)
    if true {
        b: u32 = 2
        m = &mut w.r
        *m := &b
    }
    *w.r
}
