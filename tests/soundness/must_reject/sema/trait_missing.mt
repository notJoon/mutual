trait Show<t> { fn show(x: &t) -> u32 }
fn f(x: &u32) -> u32 = show(x)
