-- rejects borrow_conflict
struct D { a: u32, b: u32 }
fn get(d: &D) -> &u32 { &d.a }
fn set(d: &mut D) { d.a := 9 }
fn test(d: &mut D) -> u32 {
    t = get(&*d)
    set(&mut d)
    *t
}
fn main() -> u32 { mut x = D(a: 1, b: 2); test(&mut x) }
