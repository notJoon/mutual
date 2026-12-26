fn choose(n: u32, enabled: bool) -> u32 {
    mut result = n
    if enabled and not (n == 0) {
        result := match n {
            7 if enabled -> n * 6
            _ -> n + 1
        }
    }
    result
}

fn main() -> u32 = choose(7, true)
