fn inner(q: &mut &mut u32) { **q := 9 }
fn main() -> u32 {
    mut x: u32 = 0
    mut m = &mut x
    inner(&mut m)
    x
}
