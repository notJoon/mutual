-- expect: 9
fn main() -> u32 { k: u32 = 3; f = x -> { y = box(x); unbox(y) + k }; f(1) + f(2) }
