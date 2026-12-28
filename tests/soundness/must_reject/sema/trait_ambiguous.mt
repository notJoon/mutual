trait Show { fn show(x: &u32) -> u32 }
impl Show for u8 { fn show(x: &u32) -> u32 = 1 }
impl Show for u16 { fn show(x: &u32) -> u32 = 2 }
fn f(x: &u32) -> u32 = show(x)
