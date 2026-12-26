fn fill(res: &out u32, n: u32) {
    if n == 0 {
        *res := 42
    } else {
        become skip(&out *res, n - 1)
    }
}
fn skip(res: &out u32, n: u32) {
    if n == 0 {
        *res := 1
    }
}
fn main() -> u32 {
    mut x: u32 = 0
    fill(&out x, 3)
    x
}
