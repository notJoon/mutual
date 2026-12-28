trait Show { fn show(&self) -> u32 }
impl Show for [u32; 2] { fn show(&self) -> u32 = 2 }
impl Show for [u32; 3] { fn show(&self) -> u32 = 3 }
fn main() -> u32 { a: [u32; 2] = [1,2]; b: [u32; 3] = [1,2,3]; a.show() + show(b) }
