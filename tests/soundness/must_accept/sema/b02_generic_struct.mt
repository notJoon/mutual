struct W<a> { v: a }
fn main() -> u32 {
    w: W<u32> = W(v: 3)
    w.v
}
