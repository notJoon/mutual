struct W<a> { v: a }
fn cast<b>(x: bool) -> b {
    w = W(v: x)
    w.v
}
fn main() -> u64 = cast::<u64>(true)
