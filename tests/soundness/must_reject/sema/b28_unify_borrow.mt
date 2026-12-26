fn two<a: ?Escape>(x: a, y: a) -> u32 = 0
fn main() -> u32 {
    p: u32 = 1
    q: u32 = 2
    two(&p, q)
}
