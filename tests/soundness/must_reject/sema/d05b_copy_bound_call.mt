fn need_copy<a: Copy + Send>(x: a) -> u32 = 0
fn main() -> u32 { need_copy(box(1)) }
