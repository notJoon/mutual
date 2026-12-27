-- rejects borrow_conflict
struct D { a: u32, b: u32 }
fn get(d: &D) -> &u32 { &d.a }
fn test(flag: bool) -> u32 {
    mut x = D(a: 1, b: 2)
    y = D(a: 3, b: 4)
    mut d = &x
    if flag { d := &y }
    t = get(d)
    x.a := 9
    *t
}
fn main() -> u32 { test(false) }
