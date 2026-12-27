struct P { b: Box<u32>, n: u32 }
fn steal(p: &P) -> Box<u32> {
    P(b, n) = *p
    b
}
fn main() -> u32 { 0 }
