fn f(p: &mut u32) -> u32 {
    r = p
    *r := 5
    q = &*r
    *q
}
fn main() -> u32 { mut x: u32 = 1; f(&mut x) }
