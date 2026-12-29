// A value moved from a sibling field can be read
// through the destination field.
fn main() {
    mut t = (box(true), box(false))
    t.0 := t.1
    print(t.0)
}
