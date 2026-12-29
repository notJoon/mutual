// Assigning to an enclosing field restores
// any components moved out of it.
fn main() {
    mut t = ((box(1u8), box(2u8)), box(3u8))
    t.0.0
    t.0 := (box(4u8), box(5u8))
    print(t)
}
