fn main() -> u32 {
    mut x: u32 = 1
    p = &x
    f = () -> p
    r = f()
    x := 2
    *r
}
