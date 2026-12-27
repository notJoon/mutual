enum C { R, G, B }
fn f(c: C) -> u32 {
    n: u32 = 1
    match (c, n) { (R, _) -> 1; (B, _) -> 2; (G, _) -> 3 }
}
fn main() -> u32 = f(B)
