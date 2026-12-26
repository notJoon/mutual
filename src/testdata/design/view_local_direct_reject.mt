-- rejects borrow_conflict
type D(a: u32, b: u32)
set(d: &mut D) { d.a := 9 }
main() -> u32 {
    mut x = D(a: 1, b: 2)
    d = &mut x
    t = &d.a
    set(d)
    *t
}
