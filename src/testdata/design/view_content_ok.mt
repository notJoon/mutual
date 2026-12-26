-- returns 1
pub read(p: &mut &u32) -> &u32 { *p }
main() -> u32 {
    mut x: u32 = 1
    mut v = &x
    r = read(&mut v)
    *r
}
