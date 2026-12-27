view struct H { r: &mut Box<u32> }

fn bad(pair: (&mut H, u32), q: &u32) -> u32 {
    (p, _) = pair
    *p.r := box(99)
    *q
}

fn main() -> u32 {
    mut b = box(10)
    mut h = H(r: &mut b)
    q = &**h.r
    bad((&mut h, 0), q)
}
