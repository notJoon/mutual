// Capturing only a Copy component in a guard
// leaves the affine component available in the next arm.
fn main() {
    t = (7u8, box(true))
    match t {
        (n, x) if {
            f = () -> n
            print(f())
            false
        } -> ()
        (_, x) -> print(unbox(x))
    }
}
