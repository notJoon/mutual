trait Get { fn get(self) -> u32 }
instance Get for u32 { fn get(self) -> u32 = self }
fn forward(p: &u32) -> u32 = p.get()
fn main() -> u32 { x: u32 = 42; forward(&x) }
