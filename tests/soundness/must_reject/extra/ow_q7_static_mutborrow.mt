static S: u32 = 1
fn set(p: &mut u32) { *p := 2 }
fn main() -> u32 { set(&mut S); S }
