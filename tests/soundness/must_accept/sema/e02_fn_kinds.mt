fn inc(x: u32) -> u32 = x + 1
fn takes_mut<f: mut u32 -> u32>(mut cb: f) -> u32 = cb(1)
fn takes_sh<f: u32 -> u32>(cb: f) -> u32 = cb(1)
fn relay<f: u32 -> u32>(cb: f) -> u32 = takes_mut(cb)
fn main() -> u32 = takes_sh(inc) + relay(inc)
