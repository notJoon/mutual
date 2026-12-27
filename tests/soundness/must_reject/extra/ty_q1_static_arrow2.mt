fn bad(v: &Vec<u32>) -> Box<dyn ((u32 -> u32) + Escape)> {
    box((x: u32) -> { q = v; x })
}
fn main() -> u32 { 0 }
