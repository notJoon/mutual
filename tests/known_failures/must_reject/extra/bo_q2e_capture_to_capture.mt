fn main() -> u32 {
    mut x: u32 = 1
    y: u32 = 0
    p = &x
    mut slot = &y
    mut k = () -> { slot := p }
    k()
    x := 2
    *slot
}
