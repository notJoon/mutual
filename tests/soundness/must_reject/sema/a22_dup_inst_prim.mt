trait Foo<t> { fn foo(x: t) -> u32 }
instance Foo<u32> { fn foo(x: u32) -> u32 = 1 }
instance Foo<u32> { fn foo(x: u32) -> u32 = 2 }
fn main() -> u32 { 0 }
