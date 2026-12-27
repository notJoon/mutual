fn twice<f: once () -> u32>(g: f) -> u32 = g() + g()
fn main() -> u32 { 0 }
