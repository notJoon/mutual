enum Opt { Nope, Just(u32) }
fn main() -> u32 {
    o = Just(1, true, "x")
    match o { Just(a) -> a; Nope -> 0 }
}
