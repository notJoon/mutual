enum Opt<a> { Nope, Just(a) }
fn main() -> u32 {
    o: Opt<u32> = Just(1)
    match o { Just(v) -> v; Nope -> 0 }
}
