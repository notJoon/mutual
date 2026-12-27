fn take(t: Box<u32>, x: u32) -> Option<u32> = Some(x + unbox(t))
fn go(o: Option<u32>) -> Option<u32> { become take(box(3), o?) }
fn main() -> u32 = match go(None) { Some(x) -> x; None -> 42 }
