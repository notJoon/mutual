linear struct Tok {}
linear enum O { S(Tok), N }
fn consume(t: Tok) { Tok() = t }
fn f(o: O) {
    match o {
        S(t) -> consume(t)
        N -> ()
    }
}
fn main() -> u32 { f(N); 0 }
