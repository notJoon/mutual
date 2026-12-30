// A guard cannot reassign the view that the subject goes through.
fn main() {
    mut a = 1u8
    mut b = 2u8
    mut r = &mut a
    match *r {
        n if {
            r := &mut b
            n == 1
        } -> print(*r)
        _ -> print(0u8)
    }
}
