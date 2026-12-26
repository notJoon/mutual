-- pair: OR
-- expect: 42
fn fill(p: &out u32, n: u32, acc: u32) {
    if n == 0 {
        *p := acc
    } else {
        become fill(&out *p, n - 1, acc + 7)
    }
}
fn main() -> u32 {
    mut x: u32 = 0
    fill(&out x, 6, 0)
    x
}
