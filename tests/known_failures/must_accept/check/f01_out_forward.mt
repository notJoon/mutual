fn fill(o: &out u32, n: u32) {
    if n == 0 { *o := 1 } else { fill(o, n - 1) }
}
fn main() -> u32 {
    mut x: u32 = 0
    fill(&out x, 2)
    x
}
