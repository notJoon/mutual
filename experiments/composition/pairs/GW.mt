-- pair: GW
-- expect: 42
fn alternate<t: Copy>(a: t, b: t, n: u32) -> t {
    mut x = a
    mut y = b
    mut i: u32 = 0
    while i < n {
        tmp = x
        x := y
        y := tmp
        i := i + 1
    }
    x
}
fn main() -> u32 {
    alternate(2, 40, 3) + alternate(2, 40, 4)
}
