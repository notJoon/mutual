// A move on a path that returns leaves
// the value available on the continuing path.
fn f(k: bool) {
    x = box(k)
    if k {
        print(unbox(x))
        return
    }
    print(unbox(x))
}

fn main() {
    f(true)
    f(false)
}
