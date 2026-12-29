// A match nested in a guard cannot move an affine binding from the outer pattern.
fn main() {
    x = (box(true), false)
    match x {
        (b, k) if match k {
            false -> unbox(b)
            true -> true
        } -> ()
        (b, _) -> print(unbox(b))
    }
}
