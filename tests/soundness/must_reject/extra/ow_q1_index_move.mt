fn take(b: Box<u32>) -> u32 { *b }
fn f(p: &mut [Box<u32>; 2]) -> u32 { b = p[0]; n = take(b); p[1] := box(n); n }
fn main() -> u32 { mut a = [box(1), box(2)]; n = f(&mut a); n + take(a[0]) }
