-- pair: WU
-- expect: 42
fn next(a: u32, b: u32) -> (u32, u32) {
    (b, a + b)
}
fn main() -> u32 {
    mut a: u32 = 0
    mut b: u32 = 1
    mut i: u32 = 0
    loop {
        if i == 8 {
            break
        }
        (x, y) = next(a, b)
        a := x
        b := y
        i := i + 1
    }
    a + b * 1 - 13
}
