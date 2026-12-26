type P(a: u32)
static S: P = P(a: 1)
fn main() -> u32 { S.a := 2; S.a }
