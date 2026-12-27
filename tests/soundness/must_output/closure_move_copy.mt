-- expect: 0
-- a `move` closure mutates its own copy of n
fn twice<f: mut () -> ()>(mut g: f) { g(); g() }
fn main() -> u32 { mut n: u32 = 0; twice(move () -> { n += 1 }); n }
