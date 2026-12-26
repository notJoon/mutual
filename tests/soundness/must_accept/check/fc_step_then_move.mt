fn step(v: &mut u32) -> &mut u32 from v { *v := *v + 1; v }
fn main() -> u32 {
    mut x: u32 = 1
    mut r = &mut x
    r := step(&mut r)
    s = r
    *s + 1
}
