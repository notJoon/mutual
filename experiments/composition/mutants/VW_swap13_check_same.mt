-- pair: VW
-- expect: 42
fn max(a: &u32, b: &u32) -> &u32 from a, b {
    if *a > *b {
        a
    } else {
        b
    }
}
fn main() -> u32 {
    x: u32 = 10
    y: u32 = 42
    mut best = &x
    z: u32 = 30
    mut i: u32 = 0
    while i < 2 {
        if i == 0 {
            best := max(best, &y)
        } else {
            best := max(best, &z)
        }
        i := i + 1
    }
    *best
}
