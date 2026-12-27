trait Show { fn show(&self) -> u32 }
struct NoShow { v: u32 }
fn use_show<a: Show>(x: a) -> u32 = 1
fn main() -> u32 = use_show(NoShow(v: 1))
