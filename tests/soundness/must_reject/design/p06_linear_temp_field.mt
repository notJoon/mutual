linear struct Tok { s: usize }
fn mk() -> Tok = Tok(s: 0)
fn main() -> usize {
    mk().s
}
