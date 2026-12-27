struct S {}
impl S { fn f(&self) -> u32 = 0 }
trait T { fn f(&self) -> u32 }
instance T for S { fn f(&self) -> u32 = 1 }
fn main() -> u32 = S().f()
