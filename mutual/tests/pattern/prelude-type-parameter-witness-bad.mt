// A type parameter `Option` hides the prelude enum and `Level::None` hides
// its variant, so no path names the missing `None`.
enum Level { None, Low }

fn f<Option>(x: Option) -> u8 {
    match Some(1u8) {
        Some(v) -> v
    }
}

fn main() {
    print(f(Level::Low))
}
