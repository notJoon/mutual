trait Foo { fn foo(self) -> u32 }
struct Bar { v: u32 }
instance Foo for Bar { fn foo(self, extra: bool) -> bool = extra }
fn main() -> u32 { 0 }
