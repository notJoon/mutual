-- rejects borrow_conflict
view type D(a: &u32)
pub get(d: &D) -> &u32 { d.a }
main() -> u32 {
    mut x: u32 = 1
    d = D(a: &x)
    t = get(&d)
    x := 9
    *t
}
