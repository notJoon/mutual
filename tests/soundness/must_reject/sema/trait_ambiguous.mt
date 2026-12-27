trait Show { fn show(x: &u32) -> u32 }
instance Show for u8 { fn show(x: &u32) -> u32 = 1 }
instance Show for u16 { fn show(x: &u32) -> u32 = 2 }
fn f(x: &u32) -> u32 = show(x)
