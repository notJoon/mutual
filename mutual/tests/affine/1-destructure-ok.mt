// Each component moved during destructuring
// can be used through its new binding.
fn main() {
    t = (box(true), box(false))
    (x, y) = t
    print((unbox(y), unbox(x)))
}
