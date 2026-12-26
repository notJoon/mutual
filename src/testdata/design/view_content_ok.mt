-- returns 1
pub fn read(p: &mut &u32) -> &u32 { *p }
fn main() -> u32 {
    mut x: u32 = 1
    mut v = &x
    r = read(&mut v)
    *r
}
