view struct H { m: &mut &u32 }
fn main() -> u32 {
    a: u32 = 1
    mut r: &u32 = &a
    if true {
        b: u32 = 2
        h = H(m: &mut r)
        *h.m := &b
    }
    *r
}
