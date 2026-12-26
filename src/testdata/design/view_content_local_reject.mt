-- rejects borrow_conflict
pub read(p: &mut &u32) -> &u32 { *p }
main() -> u32 {
    mut x: u32 = 1
    mut v = &x
    m = &mut v
    r = read(m)
    x := 9
    *r
}
