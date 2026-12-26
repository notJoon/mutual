type C = R | G | B
fn f(c: C) -> u32 = match (c, 1) { (R, _) -> 1; (B, _) -> 2; (G, _) -> 3 }
fn main() -> u32 = f(B)
