fn bad() -> Box<dyn ((mut u32 -> u32) + Escape)> {
    mut n: u32 = 0
    box(x -> { n += x; n })
}
fn main() -> u32 { 0 }
