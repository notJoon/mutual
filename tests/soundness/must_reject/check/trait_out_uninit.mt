trait Fill<t> { fn fill(s: &t, dst: &out u32) }
instance Fill<u32> { fn fill(s: &u32, dst: &out u32) {} }
