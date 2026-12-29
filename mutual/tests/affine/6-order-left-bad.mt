// Capture constraints from a closure checked first
// also apply to later arguments.
fn apply<a>(f: a -> (() -> a), x: a) -> (() -> a) {
    f(x)
}

fn main() {
    f = apply(y -> () -> y, box(true))
    g = f
    print((f(), g()))
}
