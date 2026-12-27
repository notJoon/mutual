linear struct Tok {}
fn use_(t: Tok) { Tok() = t }
fn main() -> u32 { (a, b) = (Tok(), Tok()); use_(a); use_(b); 0 }
