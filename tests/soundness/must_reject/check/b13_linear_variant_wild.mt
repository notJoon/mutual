linear struct Tok {}
linear enum E { V(Tok, Tok) }
fn consume(t: Tok) { Tok() = t }
fn bad(e: E) {
    match e { V(x, _) -> consume(x) }
}
fn main() -> u32 { bad(V(Tok(), Tok())); 0 }
