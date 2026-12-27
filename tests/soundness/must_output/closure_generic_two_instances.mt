-- expect: 42 (2 + 40)
-- one closure type per instance of its owner
fn first<t: Copy>(x: t, y: t) -> t { c = () -> x; c() }
fn main() -> u32 {
    a: u64 = first(40, 1)
    b: u32 = first(2, 3)
    if a == 40 { b + 40 } else { 0 }
}
