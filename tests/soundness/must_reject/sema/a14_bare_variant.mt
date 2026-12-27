enum Opt { Nope, Just(u32) }
fn main() -> u32 {
    o: Opt = Just
    match o { Just(x) -> x; Nope -> 0 }
}
