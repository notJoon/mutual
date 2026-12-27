view struct H { rr: & &u32 }
fn main() -> u32 {
    mut a: u32 = 1
    r = &a
    h = H(rr: &r)
    a := 2
    **h.rr
}
