fn id(p: &mut &u32) -> &mut &u32 = p
fn put(slot: &mut &u32) {
    r = id(&mut slot)
    *r := *r
}
fn main() -> u32 {
    g: u32 = 1
    mut s: &u32 = &g
    put(&mut s)
    *s
}
