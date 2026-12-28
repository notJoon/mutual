trait Foo { fn foo(self) -> u32 }
struct Baz { v: u32 }
impl Foo for Baz { }
fn main() -> u32 { 0 }
