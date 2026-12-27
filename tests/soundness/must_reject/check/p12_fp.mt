fn id(p: &mut &u32) -> &mut &u32 = p
fn put(fp: fn (&mut &u32 -> &mut &u32), slot: &mut &u32) {
    local: u32 = 5
    r = fp(&mut slot)
    *r := &local
}
fn main() -> u32 {
    g: u32 = 1
    mut s: &u32 = &g
    put(id, &mut s)
    *s
}
