fn apply<f: ?Escape + (mut &u32 -> ())>(x: &u32, mut k: f) { k(x) }
fn inner(slot: &mut &u32) {
    z: u32 = 7
    apply(&z, x -> { *slot := x })
}
fn main() -> u32 {
    y: u32 = 5
    mut s = &y
    inner(&mut s)
    *s
}
