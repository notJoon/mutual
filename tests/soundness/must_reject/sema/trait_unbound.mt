trait Show<t> { fn show(x: &t) -> u32 }
fn f<t>(x: &t) -> u32 = show(x)
