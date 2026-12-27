struct B { v: u32 }
fn get(b: &B) -> &u32 { &b.v }
fn main() -> u32 {
    r = get(B(v: 3))
    *r
}
