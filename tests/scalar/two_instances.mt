-- Two instances of one trait method must get distinct native symbols.
trait Size<t> { fn size(x: &t) -> u32 }
instance Size<u32> { fn size(x: &u32) -> u32 = 4 }
instance Size<bool> { fn size(x: &bool) -> u32 = 1 }
fn main() -> u32 = 7
