trait Foo { fn foo(&self) -> u32 }
struct Bar { v: u32 }
instance Foo for Bar { fn foo(&self) -> u32 = 9 }
fn call<a: Foo>(x: &a) -> bool = x.foo()
fn main() -> bool = call(&Bar(v: 1))
