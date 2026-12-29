// After a value is moved to a sibling field,
// the original field cannot be read.
fn main() {
    mut t = (box(true), box(false))
    t.0 := t.1
    print(t.1)
}
