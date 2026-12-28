trait T { fn f(&self) }
impl T for u32 { fn f(n: &u32) {} }
