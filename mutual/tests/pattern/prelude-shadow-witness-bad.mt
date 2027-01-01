// `None` is `Level::None` here, so the missing prelude variant is
// `Option::None`.
enum Level { None, Low }

fn main() {
    print(match Some(1u8) {
        Some(_) -> 1u8
    })
}
