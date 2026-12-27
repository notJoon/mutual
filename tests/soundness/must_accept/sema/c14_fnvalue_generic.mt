fn id<a>(x: a) -> a = x
fn g<p, q>(x: p, y: q) -> p {
    f = id
    f(x)
}
fn main() -> u32 { f = id; f(5) }
