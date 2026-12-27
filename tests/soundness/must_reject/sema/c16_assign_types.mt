struct P { x: u32 }
fn main() -> u32 {
    mut p = P(x: 1)
    p.x := true
    p.x
}
