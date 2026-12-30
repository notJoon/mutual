// A guard may read through the view that the subject goes through.
fn main() {
    mut a = 1u8
    r = &mut a
    match *r {
        n if {
            k = *r
            n == k
        } -> print(n)
        _ -> print(0u8)
    }
}
