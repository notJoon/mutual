-- rejects borrow_conflict
view struct D { a: &u32 }
pub fn get(d: &D) -> &u32 { d.a }
fn main() -> u32 {
    mut x: u32 = 1
    d = D(a: &x)
    t = get(&d)
    x := 9
    *t
}
