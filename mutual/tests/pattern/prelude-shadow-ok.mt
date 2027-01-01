// A declaration shadows only the prelude names it declares, and `Option::None` names the
// shadowed one.
enum Level { None, Low }

fn rank(o: Option<Level>) -> u8 {
    match o {
        Option::None -> 0,
        Some(None) -> 1,
        Some(Level::Low) -> 2,
    }
}

fn main() {
    print(rank(Option::None))
    print(rank(Some(None)))
    print(rank(Some(Low)))
}
