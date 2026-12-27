enum Opt { Nope, Just(bool) }
fn f(o: Opt) -> u32 {
    match o {
        Just(true) -> 1
        Nope -> 0
    }
}
fn main() -> u32 = f(Just(false))
