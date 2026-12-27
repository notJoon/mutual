fn g(p: &u32) -> u32 = *p
fn f(a: u32) -> u32 { become g(a) }
fn main() -> u32 = f(41)
