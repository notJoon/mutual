-- expect: 42 (7 * 6)
fn mk(k: u32) -> Box<dyn ((u32 -> u32) + Escape)> = box(move (x: u32) -> x * k)
fn main() -> u32 {
    f = mk(6)
    f(7)
}
