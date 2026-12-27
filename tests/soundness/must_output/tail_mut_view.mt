struct P { x: u32 }
fn add(s: &mut P, x: u32) -> u32 { s.x := s.x + x; s.x }
fn forward(p: &mut P) -> u32 { become p.add(p.x) }
fn main() -> u32 { mut p = P(21); forward(&mut p) }
