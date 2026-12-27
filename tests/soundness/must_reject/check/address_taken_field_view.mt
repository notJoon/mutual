view struct H { r: &u32 }

fn bad(x: &u32) -> &u32 {
    mut h = H(r: x)
    h := H(r: x)
    y: u32 = 9
    p = &mut h.r
    *p := &y
    h.r
}

fn main() -> u32 {
    x: u32 = 1
    *bad(&x)
}
