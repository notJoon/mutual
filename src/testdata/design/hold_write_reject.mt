-- rejects borrow_conflict
pub hold(p: &mut &u32) -> & &u32 { &*p }
main() -> u32 {
    x: u32 = 1
    y: u32 = 2
    mut v = &x
    r = hold(&mut v)
    v := &y
    **r
}
