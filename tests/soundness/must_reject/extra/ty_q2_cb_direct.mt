fn bad() -> u32 {
    y: u32 = 2
    mut v: &u32 = &y
    mut x: u32 = 1
    mut cb = (p: &u32) -> { v := p }
    cb(&x)
    x := 9
    *v
}
fn main() -> u32 { 0 }
