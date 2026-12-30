// Following a guarded view to write a sibling field leaves the view slot intact.
fn main() {
    mut p = (1u8, 2u8)
    r = &mut p
    match r.0 {
        n if {
            r.1 := 3
            n == 1
        } -> print(r.1)
        _ -> ()
    }
}
