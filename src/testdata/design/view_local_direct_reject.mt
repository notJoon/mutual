-- rejects borrow_conflict
struct D { a: u32, b: u32 }
fn set(d: &mut D) { d.a := 9 }
fn main() -> u32 {
    mut x = D(a: 1, b: 2)
    d = &mut x
    t = &d.a
    set(&mut d)
    *t
}
