-- pair: EX
-- expect: 42
pub type Opt = Some(u32) | None
pub type H(pub o: Opt, pub n: u32)
pub fn slot(h: &H) -> &Opt from h.o = &h.o
fn main() -> u32 {
    mut h = H(o: Some(40), n: 0)
    r = slot(&h)
    h.n := 2
    match *r {
        Some(x) -> x + h.n
        None -> 0
    }
}
