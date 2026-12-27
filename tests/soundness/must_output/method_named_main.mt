-- expect: 1
trait T<t> { fn main(x: &t) -> u32 }
instance T<u8> { fn main(x: &u8) -> u32 = 99 }
fn main() -> u32 = 1
