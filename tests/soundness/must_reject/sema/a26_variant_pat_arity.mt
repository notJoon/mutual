enum Opt { Nope, Just(u32) }
fn main() -> u32 {
    o = Just(1)
    match o { Just(a, b) -> a; Nope -> 0 }
}
