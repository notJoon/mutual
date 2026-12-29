// The Copy constraint is rejected when
// the captured type resolves to Box.
fn main() {
    f = x -> () -> (x, x)
    print(f(box(true))())
}
