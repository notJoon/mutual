trait T { fn f(&self) }
instance T for u32 { fn f(n: &u32) {} }
