fn main() -> u32 {
    mut a: u32 = 1
    mut r = &a
    m = &mut r
    a := 2
    **m
}
