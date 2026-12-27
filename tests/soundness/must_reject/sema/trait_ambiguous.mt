trait Show<t> { fn show(x: &u32) -> u32 }
instance Show<u8> { fn show(x: &u32) -> u32 = 1 }
instance Show<u16> { fn show(x: &u32) -> u32 = 2 }
fn f(x: &u32) -> u32 = x.show()
