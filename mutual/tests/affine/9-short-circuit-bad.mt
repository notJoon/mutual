// The checker deliberately retains a move at the join point
// even when false short-circuits the right operand.
fn main() {
    x = box(true)
    false && unbox(x)
    print(x)
}
