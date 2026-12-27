-- returns 2
pub view struct D { a: &u32, pub b: u32 }
pub fn get(d: &mut D) -> &u32 from d.b { &d.b }
fn main() -> u32 {
    x: u32 = 1
    mut d = D(a: &x, b: 2)
    t = get(&mut d)
    n = *t
    d.b := 9
    n
}
