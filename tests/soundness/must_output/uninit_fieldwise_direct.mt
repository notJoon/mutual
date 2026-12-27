struct P { a: u32, b: u32 }
fn main() -> u32 {
    mut p: P
    p.a := 40
    p.b := 2
    p.a + p.b
}
