trait Foo<t> { fn foo(x: t) -> u32 }
instance Foo<u32> { fn foo(x: u32) -> u32 = 1 }
fn main() -> bool {
    x: u32 = 5
    x.foo()
}
