-- rejects borrow_conflict
pub read(p: & &u32) -> &u32 { *p }
main() -> u32 {
    mut x: u32 = 1
    v = &x
    r = read(&v)
    x := 9
    *r
}
