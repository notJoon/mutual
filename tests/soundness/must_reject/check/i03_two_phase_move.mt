struct P { a: u32 }
fn put(obj: &mut P, o: P) -> u32 { obj.a := 9; o.a }
fn main() -> u32 {
    mut p = P(a: 1)
    p.put(p)
}
