extern fn ext() -> u32
fn f() -> u32 { unsafe { become ext() } }
fn main() -> u32 = f()
