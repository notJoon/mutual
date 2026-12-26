fn main() -> u32 {
    mut x: u32 = 1
    mut y: u32 = 0
    mut keep = &mut y
    mut i: u32 = 0
    while i < 2 {
        r = &mut x
        *r := 3
        *keep := 7
        *r := 4
        keep := r
        i := i + 1
    }
    x
}
