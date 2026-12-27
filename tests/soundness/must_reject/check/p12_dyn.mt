fn put(fp: &dyn (&mut &u32 -> &mut &u32), slot: &mut &u32) {
    local: u32 = 5
    r = fp(&mut slot)
    *r := &local
}
fn main() -> u32 {
    g: u32 = 1
    mut s: &u32 = &g
    c = (p: &mut &u32) -> p
    put(&c, &mut s)
    *s
}
