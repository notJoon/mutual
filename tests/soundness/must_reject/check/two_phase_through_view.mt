struct S { a: u32, b: u32 }
impl S {
    fn bump(&mut self) { self.a := self.a + 1 }
}
fn stale(v: &mut S) -> u32 {
    first = &v.a
    v.bump()
    *first
}
fn main() -> u32 { mut s = S(a: 1, b: 2); stale(&mut s) }
