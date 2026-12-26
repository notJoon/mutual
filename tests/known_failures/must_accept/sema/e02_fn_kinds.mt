fn inc(x: u32) -> u32 = x + 1
fn takes_mut(mut f: mut u32 -> u32) -> u32 = f(1)
fn takes_sh(f: u32 -> u32) -> u32 = f(1)
fn relay(f: u32 -> u32) -> u32 = takes_mut(f)
fn main() -> u32 { takes_sh(inc) }
