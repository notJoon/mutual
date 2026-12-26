trait Foo<t> { fn foo(x: t) -> u32 }
type Bar(v: u32)
instance Foo<Bar> { fn foo(x: Bar, extra: bool) -> bool = extra }
type Baz(v: u32)
instance Foo<Baz> { }
fn main() -> u32 { 0 }
