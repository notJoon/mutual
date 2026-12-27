view struct W { r: &u32 }
fn set(w: &mut W, v: &u32) { w.r := v }
fn main() -> u32 {
    a: u32 = 1
    mut w = W(r: &a)
    if true {
        b: u32 = 2
        set(&mut w, &b)
    }
    *w.r
}
