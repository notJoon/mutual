trait Foo { fn foo(self) -> u32 }
instance Foo for u32 { fn foo(self) -> u32 = 1 }
fn main() -> bool {
    x: u32 = 5
    x.foo()
}
