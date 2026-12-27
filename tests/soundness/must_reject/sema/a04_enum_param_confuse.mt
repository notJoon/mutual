enum Opt<a> { Nope, Just(a) }
fn cast<b, c>(o: Opt<c>) -> b {
    match o {
        Just(v) -> v
        Nope -> panic()
    }
}
fn main() -> u64 {
    o: Opt<bool> = Just(true)
    cast::<u64, bool>(o)
}
