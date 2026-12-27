trait Get<t> { fn get(x: t) -> u32 }
instance Get<u32> { fn get(x: u32) -> u32 = x }
fn forward(p: &u32) -> u32 = p.get()
fn main() -> u32 { x: u32 = 42; forward(&x) }
