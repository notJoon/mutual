trait Length where Self: ?Escape { fn len(&self) -> usize }
instance Length for &str { fn len(&self) -> usize = 77 }
fn main() -> usize { s: &str = "é"; s.len() * 100 + len(&s) }
