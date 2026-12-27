fn fail(z: u32) -> bool = 1 / z == 0

fn main() -> bool {
    a = false and fail(0)
    b = true or fail(0)
    match a != b {
        true if not a -> b
        _ -> false
    }
}
