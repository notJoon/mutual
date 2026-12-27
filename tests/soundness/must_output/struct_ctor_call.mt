type P(a: u32, b: u32)
linear type Tok()
fn use_(t: Tok) -> u32 { Tok() = t; 1 }
fn main() -> u32 {
 p = P(3, 4)
 p.a * 10 + p.b + use_(Tok())
}
