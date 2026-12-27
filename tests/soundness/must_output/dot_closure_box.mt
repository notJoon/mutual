trait Apply where Self: u32 -> u32 { fn apply(&self) -> u32 }
instance<f: u32 -> u32> Apply for f { fn apply(&self) -> u32 = self(41) }
fn main() -> u32 { b = box((n: u32) -> n + 1); b.apply() }
