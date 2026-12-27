view struct H { m: &mut &u32 }
fn main() -> u32 {
    a: u32 = 1
    mut r: &u32 = &a
    mut h = H(m: &mut r)
    hh = &mut h
    if true {
        b: u32 = 2
        *hh.m := &b
    }
    *r
}
