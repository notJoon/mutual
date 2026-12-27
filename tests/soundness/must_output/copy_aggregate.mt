copy struct P { a: u32, b: u32 }
fn main() -> u32 {
    p = P(a: 1, b: 2)
    mut q = p
    q.a := 5
    p.a + p.b
}
