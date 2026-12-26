fn choose(x: i8) -> i8 = match x {
    0 -> 1
    n if -8 < n and n < 0 -> n >> 1
    _ -> -3
}

fn main() -> i8 = if choose(-7) == -4 { -128 } else { 0 }
