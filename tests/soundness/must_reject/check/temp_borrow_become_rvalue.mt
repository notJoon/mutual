copy struct S { v: u32 }
fn g(p: &S) -> u32 = p.v
fn f() -> u32 { become g(&S(v: 3)) }
fn main() -> u32 = f()
