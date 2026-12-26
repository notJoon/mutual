fn main() -> u32 {
    mut x: u32 = 1
    mut r: &u32 = &x
    m = &mut r
    q = &**m
    x := 2
    *q
}
