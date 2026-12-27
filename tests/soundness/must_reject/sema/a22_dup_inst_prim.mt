trait Foo { fn foo(self) -> u32 }
instance Foo for u32 { fn foo(self) -> u32 = 1 }
instance Foo for u32 { fn foo(self) -> u32 = 2 }
fn main() -> u32 { 0 }
