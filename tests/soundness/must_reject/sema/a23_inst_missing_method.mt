trait Foo<t> { fn foo(x: t) -> u32 }
type Baz(v: u32)
instance Foo<Baz> { }
fn main() -> u32 { 0 }
