struct P { x: u32 }
fn f(p: P) -> u32 {
    match p {
        P(x: 5) -> 1
    }
}
fn main() -> u32 = f(P(x: 6))
