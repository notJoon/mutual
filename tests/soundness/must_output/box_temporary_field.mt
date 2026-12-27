-- expect: 3
struct P { b: Box<u32>, n: u32 }
fn make() -> P = P(b: box(7), n: 3)
fn main() -> u32 { make().n }
