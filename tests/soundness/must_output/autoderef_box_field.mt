-- expect: 5
struct S { a: u32 }
fn main() -> u32 { mut b: Box<S> = box(S(a: 5)); r: &mut Box<S> = &mut b; r.a }
