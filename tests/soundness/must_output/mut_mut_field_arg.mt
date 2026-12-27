view struct H { r: &mut u32 }
fn inner(q: &mut &mut u32) { **q := 9 }
fn main() -> u32 {
    mut x: u32 = 0
    mut h = H(r: &mut x)
    inner(&mut h.r)
    x
}
