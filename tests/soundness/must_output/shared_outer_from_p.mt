fn rd2(p: & &mut u32) -> &u32 from p { &**p }
fn main() -> u32 {
    mut x: u32 = 1
    m: &mut u32 = &mut x
    r = rd2(&m)
    v = *r
    *m := 2
    v + *m
}
