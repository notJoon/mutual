-- returns 1
type D(a: u32, b: u32)
fn get(d: &D) -> &u32 { &d.a }
fn main() -> u32 {
    mut x = D(b: 2, a: 1)
    t = get(&x)
    x.b := 9
    *t
}
