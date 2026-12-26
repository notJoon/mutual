linear type Tok(s: usize)
fn mk() -> Tok = Tok(s: 0)
fn done(t: Tok) { Tok(s: _) = t }
fn fill(dst: &out Tok) { *dst := mk() }
fn main() -> u32 {
    mut t = mk()
    fill(&out t)
    done(t)
    1
}
