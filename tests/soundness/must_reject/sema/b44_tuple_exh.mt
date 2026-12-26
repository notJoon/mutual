fn f(t: (bool, bool)) -> u32 {
    match t {
        (true, true) -> 1
    }
}
fn main() -> u32 = f((false, false))
