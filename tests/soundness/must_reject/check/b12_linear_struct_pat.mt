linear struct Tok {}
linear struct L2 { a: Tok, b: Tok }
fn consume(t: Tok) { Tok() = t }
fn bad(l: L2) {
    L2(a: x) = l
    consume(x)
}
fn main() -> u32 { bad(L2(a: Tok(), b: Tok())); 0 }
