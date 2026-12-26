fn main() -> u32 {
    mut x: u32
    mut y: [u32; 2]
    y := [1, 2]
    x := y[1]
    r = &x
    *r + y[0]
}
