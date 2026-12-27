view struct W { r: &u32 }
fn main() -> u32 {
    x: u32 = 1
    mut w = W(r: &x)
    if true {
        y: u32 = 2
        w.r := &y
    }
    *w.r
}
