linear struct Tok {}
fn consume(t: Tok) { Tok() = t }
fn init(o: &out Tok) { *o := Tok() }
fn main() -> u32 {
    mut t = Tok()
    init(&out t)
    consume(t)
    0
}
