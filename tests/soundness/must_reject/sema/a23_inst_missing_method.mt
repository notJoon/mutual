trait Foo<t> { fn foo(x: t) -> u32 }
struct Baz { v: u32 }
instance Foo<Baz> { }
fn main() -> u32 { 0 }
