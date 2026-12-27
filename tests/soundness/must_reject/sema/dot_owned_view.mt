struct P { x: u32 }
fn get(x: P) -> u32 = x.x
fn forward(p: &P) -> u32 = p.get()
