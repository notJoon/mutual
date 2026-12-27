trait Free<t> { fn free(x: &t) -> u32 }
instance Free<u32> { fn free(x: &u32) -> u32 = 3 }
fn main() -> u32 { x: u32 = 1; free(&x) }
