// A wildcard leaves an affine payload available.
enum T {
    V((Box<bool>, bool))
}

fn main() {
    t = V((box(true), false))
    match t {
        V((_, false)) -> print(false)
        _ -> ()
    }
    print(t)
}
