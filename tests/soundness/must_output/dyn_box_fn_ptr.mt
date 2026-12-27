-- expect: 42 (41 + 1)
fn add1(x: u32) -> u32 = x + 1
fn main() -> u32 {
    g: fn (u32 -> u32) = add1
    b: Box<dyn ((u32 -> u32) + Escape)> = box(g)
    b(41)
}
