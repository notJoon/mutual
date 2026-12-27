fn accept<t>(p: &t, f: fn (t -> u32)) -> u32 = 0
fn id(x: u32) -> u32 = x
fn main() -> u32 = accept(&(return 1), id)
