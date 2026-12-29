// A destructured tuple's fields cannot be read again.
fn main() {
    t = (box(true), box(false))
    (x, y) = t
    print(t.0)
}
