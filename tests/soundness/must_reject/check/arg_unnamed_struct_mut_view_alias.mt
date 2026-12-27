view struct H { r: &mut Box<u32> }
view struct Wrap { p: &mut H }

fn bad(w: Wrap, q: &u32) -> u32 {
    *w.p.r := box(99)
    *q
}

fn main() -> u32 {
    mut b = box(10)
    mut h = H(r: &mut b)
    q = &**h.r
    bad(Wrap(p: &mut h), q)
}
