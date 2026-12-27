-- expect: 9
fn main() -> u32 { mut x: u32 = 1; mut c = () -> { x := x + 4 }; c(); c(); x }
