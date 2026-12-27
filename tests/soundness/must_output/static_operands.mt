static G: u32 = 5
fn id(x: u32) -> u32 = x
fn a1() -> u32 = if G == 5 { 1 } else { 2 }
fn a2() -> u32 = match G { 5 -> 1; _ -> 2 }
fn a3() -> u32 = id(G)
fn a4() -> u32 = G
fn a5() -> u32 { x: (u32, u32) = (G, 1); 0 }
fn main() -> u32 = a1() + a2() + a3() + a4() + a5()
