// A guard may move and refill a component disjoint from the subject.
fn main() {
    mut p = (box(1u8), 2u8)
    match p.1 {
        n if {
            q = p.0
            p.0 := box(5u8)
            true
        } -> print(n)
        _ -> ()
    }
    print(p)
}
