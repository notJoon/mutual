// A guard cannot move a value out through a pattern binding.
fn main() {
    p = (box(1u8), 2u8)
    match p {
        (b, _) if {
            print(unbox(b))
            true
        } -> ()
        _ -> ()
    }
}
