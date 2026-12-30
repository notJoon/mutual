// A loop over a lambda parameter is resolved by the call, whichever argument comes first.

fn apply<a>(g: a -> (), x: a) {
    g(x)
}

fn apply2<a>(x: a, g: a -> ()) {
    g(x)
}

fn main() {
    apply(v -> {
        for e in v {
            print(e)
        }
    }, [1u8, 2])
    apply2([1u8, 2], v -> {
        for e in v {
            print(e)
        }
    })
}
