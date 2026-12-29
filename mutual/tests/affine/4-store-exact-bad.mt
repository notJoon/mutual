// Assigning to a sibling field leaves the moved component unavailable.
fn main() {
    mut t = ((box(1u8), box(2u8)), box(3u8))
    t.0.1
    t.0.0 := box(7u8)
    print(t.0)
}
