type P(b: Box<u32>, n: u32)
fn steal(p: &P) -> Box<u32> {
    P(b, n) = *p
    b
}
fn steal2(p: &P) -> Box<u32> {
    match *p { P(b, n) -> b }
}
fn main() -> u32 { 0 }
