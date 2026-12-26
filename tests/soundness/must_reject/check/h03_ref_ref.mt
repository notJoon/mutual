fn main() -> u32 {
    mut x: u32 = 1
    r: &u32 = &x
    rr = &r
    q = &**rr
    x := 2
    *q
}
