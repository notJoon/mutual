-- rejects borrow_conflict
pub fn read(p: &mut &u32) -> &u32 { *p }
fn main() -> u32 {
    mut x: u32 = 1
    mut v = &x
    m = &mut v
    r = read(&mut m)
    x := 9
    *r
}
