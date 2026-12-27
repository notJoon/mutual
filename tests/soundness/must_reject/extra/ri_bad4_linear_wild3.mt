linear struct Tok {}
fn use_(t: Tok) { Tok() = t }
fn main() -> u32 { (a, b, _) = (Tok(), Tok(), Tok()); use_(a); use_(b); 0 }
