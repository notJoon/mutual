// A module `Option` and the prelude `Option` are different types.
enum Option<a> { Nothing, Just(a) }

fn take(x: Option<u8>) -> u8 { 1 }

fn main() {
    x = Some(1u8)
    print(take(x))
}
