fn id<t: ?Escape>(x: t) -> t = x
fn bad(mut x: u32) -> u32 {
    _ = id(&out x)
    0
}
fn main() -> u32 { 0 }
