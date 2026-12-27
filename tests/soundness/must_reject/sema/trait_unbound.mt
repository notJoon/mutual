trait Show { fn show(&self) -> u32 }
fn f<t>(x: &t) -> u32 = show(x)
