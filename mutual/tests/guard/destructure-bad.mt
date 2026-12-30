// A destructuring statement in a guard moves the subject like any other move.
fn main() {
    a = (box(1u8), box(2u8))
    match a {
        _ if {
            (c, d) = a
            true
        } -> ()
        _ -> ()
    }
}
