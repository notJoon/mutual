-- pair: EX
-- expect: 42
pub enum Opt { Some(u32), None }
pub struct H { pub o: Opt, pub n: u32 }
pub fn peek(h: &H, d: &u32) -> &u32 from h.o, d {
    match &h.o {
        Some(&x) -> x
        None -> d
    }
}
fn main() -> u32 {
    mut h = H(o: Some(40), n: 0)
    d: u32 = 0
    r = peek(&h, &d)
    h.n := 2
    *r + h.n
}
