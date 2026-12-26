trait Foo<t> { fn foo(x: &t) -> u32 }
type Bar(v: u32)
instance Foo<Bar> { fn foo(x: &Bar) -> u32 = 9 }
fn call<a: Foo>(x: &a) -> bool = x.foo()
fn main() -> bool = call(&Bar(v: 1))
