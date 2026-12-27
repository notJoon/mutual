struct S {}
impl S { fn f(&mut self) {} }
fn bad() { mut s = S(); S.f(s) }
