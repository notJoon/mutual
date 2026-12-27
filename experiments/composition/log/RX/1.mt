-- pair: RX
-- expect: 42
pub struct H { pub a: u32, pub b: u32 }
pub fn seek(h: &H, n: u32) -> &u32 from h.a {
    if n == 0 {
        &h.a
    } else {
        become seek(h, n - 1)
    }
}
fn main() -> u32 {
    mut h = H(a: 40, b: 0)
    r = seek(&h, 5)
    h.b := 2
    *r + h.b
}
