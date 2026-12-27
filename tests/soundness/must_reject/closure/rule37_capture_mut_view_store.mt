fn bad(r: &mut &u32, y: &u32) -> u32 {
    mut f = () -> { *r := y }
    f()
    0
}

fn main() -> u32 {
    v: u32 = 1
    w: u32 = 2
    mut p: &u32 = &v
    bad(&mut p, &w)
}
