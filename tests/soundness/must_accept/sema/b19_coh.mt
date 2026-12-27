struct W<a> { v: a }
trait Foo<t> { fn foo(x: &t) -> u32 }
instance Foo<W<u32>> { fn foo(x: &W<u32>) -> u32 = 1 }
instance Foo<W<bool>> { fn foo(x: &W<bool>) -> u32 = 2 }
fn main() -> u32 { 0 }
