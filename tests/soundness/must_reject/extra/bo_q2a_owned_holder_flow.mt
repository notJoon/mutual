view struct H { m: &mut &u32 }
fn put(h: H, x: &u32) { *h.m := x }
fn main() -> u32 {
    a: u32 = 1
    mut r: &u32 = &a
    if true {
        b: u32 = 2
        put(H(m: &mut r), &b)
    }
    *r
}
