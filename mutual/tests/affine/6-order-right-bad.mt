// A later closure cannot capture a value whose
// type an earlier argument fixed as affine.
fn apply<a>(x: a, f: a -> (() -> a)) -> (() -> a) {
    f(x)
}

fn main() {
    f = apply(box(true), y -> () -> y)
    g = f
    print((f(), g()))
}
