linear struct T { x: u32 }
fn take(t: T, x: u32) -> Option<u32> = match t { T(n) -> Some(x + n) }
fn go(o: Option<u32>) -> Option<u32> { become take(T(x: 3), o?) }
fn main() -> u32 = match go(None) { Some(x) -> x; None -> 42 }
