fn fail() -> bool = 1 / 0 == 0

fn main() -> bool {
    a = false and fail()
    b = true or fail()
    match a != b {
        true if not a -> b
        _ -> false
    }
}
