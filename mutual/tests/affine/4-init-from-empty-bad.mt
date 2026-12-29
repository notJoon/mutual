// The checker deliberately disallows
// initializing a tuple one field at a time.
fn main() {
    mut t: (Box<bool>, bool)
    t.0 := box(true)
    print(t)
}
