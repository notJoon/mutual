fn step(v: &mut u32) -> &mut u32 from v { *v := *v + 1; v }
fn main() -> u32 {
    mut x: u32 = 1
    mut r = &mut x
    mut i: u32 = 0
    while i < 3 {
        s = r
        r := step(&mut s)
        i := i + 1
    }
    *r
}
