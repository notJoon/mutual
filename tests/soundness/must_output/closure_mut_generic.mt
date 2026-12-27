-- expect: 2
fn twice<f: (mut () -> ()) + ?Escape>(mut g: f) { g(); g() }
fn main() -> u32 { mut n: u32 = 0; twice(() -> { n += 1 }); n }
