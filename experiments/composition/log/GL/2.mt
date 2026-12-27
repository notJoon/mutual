-- pair: GL
-- expect: 42
linear struct W<t> { v: t }
fn open<t>(w: W<t>) -> t {
    W(v: v) = w
    v
}
fn main() -> u32 {
    a = W(v: 40)
    b = W(v: true)
    n = open(a)
    if open(b) {
        n + 2
    } else {
        0
    }
}
