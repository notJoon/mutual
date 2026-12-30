// A loop over a lambda parameter later bound to a non-array is rejected.

fn apply<a>(g: a -> (), x: a) {
    g(x)
}

fn main() {
    apply(v -> {
        for e in v {
            print(e)
        }
    }, 3u8)
}
